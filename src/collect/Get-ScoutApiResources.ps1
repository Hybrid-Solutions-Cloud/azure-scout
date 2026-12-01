#Requires -Version 7.0
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

<#
.SYNOPSIS
    Per-subscription ARM REST data that Resource Graph does not index -- ported into
    src/collect from Modules/Private/Extraction/Get-AZTIAPIResources.ps1 (AB#5639/5645).

.DESCRIPTION
    Five of the legacy inventory engine's data points have no Resource Graph table at all,
    because they are not resources -- they are point-in-time computed/derived data ARM
    exposes only through its own control-plane REST endpoints:

        ResourceHealth        Microsoft.ResourceHealth/events (6-month history)
        ManagedIdentities     Microsoft.ManagedIdentity/userAssignedIdentities
        AdvisorScore          Microsoft.Advisor/advisorScore (the percentage score, distinct
                              from `Get-ScoutRawInventory -IncludeAdvisories`'s per-
                              recommendation rows, which DO come from Resource Graph)
        ReservationRecommendations   Microsoft.Consumption/reservationRecommendations
        Policy (compliance summary + custom definitions)   Microsoft.PolicyInsights /
                              Microsoft.Authorization -- the per-assignment compliance SUMMARY
                              (policyStates/latest/summarize) and the custom policy and
                              policy-set DEFINITIONS (built-in catalog read once per tenant).
                              This is not a second read of the governance step: that step
                              (Get-ScoutGovernanceDataset) reads policy ASSIGNMENTS from
                              Resource Graph's policyresources table, which carries neither
                              compliance counts nor definitions.
        ArcSites              Microsoft.Edge/sites (AB#6801) -- a normal, non-extension ARM
                              resource that can be created at subscription or resource-group
                              scope, but Resource Graph's supported-type reference does not list
                              `microsoft.edge/sites` among the `microsoft.edge/*` types it
                              indexes. It has no natural per-parent scope the way an extension
                              resource does, so it is listed once per subscription here rather
                              than through Get-ScoutArmChildResource.ps1's per-parent sweep.

    Every call is independently non-fatal: a single endpoint failing (missing RBAC,
    provider not registered, transient error) degrades that one field to $null for that one
    subscription and the run continues -- exactly the legacy function's existing behavior,
    carried forward unchanged. ARM list pagination is followed to completion. Transient
    408/429/5xx responses use bounded, response-driven retry instead of delaying every
    successful request.

.PARAMETER Subscriptions
    Subscription objects with `.id` and `.name` (the same shape `Get-ScoutRawInventory`'s
    `ResourceContainers`-derived subscription list, or the assessment platform's own
    `subscriptions` collect key, already provides).

.PARAMETER AzureEnvironment
    One of 'AzureCloud', 'AzureUSGovernment', 'AzureChinaCloud' -- selects the ARM management
    endpoint host, matching the legacy function.

.PARAMETER SkipPolicy
    Skip the three Policy REST calls (assignment summary + both definition lists) -- these
    are the heaviest of the five calls and are already covered for the assessment platform
    by `Import-Governance`.

.PARAMETER SkipManagedIdentities
    Skip the user-assigned managed-identity REST endpoint when Resource Graph is the
    authoritative source. Full inventory extraction sets this switch so one identity is not
    fetched and appended twice.

.OUTPUTS
    One `[pscustomobject]` per subscription: `Subscription` (id), `ResourceHealth`,
    `ManagedIdentities`, `AdvisorScore`, `ReservationRecommendations`, `ArcSites`,
    `PolicyAssignments`, `PolicyDefinitions`, `PolicySetDefinitions`. Any field whose REST call
    failed is `$null` for that subscription -- callers MUST NOT assume any field is populated.

    Issue #104: a `$null` field cannot tell "the call failed" from "this subscription has none" (a 404 on
    the Advisor score is the second). `FieldStatus` says which: one property per field that was ASKED,
    `Answered` (a document, an empty list or an accepted 404) or `Failed`. A field that was not asked
    (a `-DefinitionsOnly` sweep skips five of them) has no property at all.

.NOTES
    Tracks ADO AB#5639 (Task AB#5645, Epic AB#5638).

    Ported (not just wrapped) rather than calling the legacy `Get-AZSCAPIResources`
    directly: `src/` files are dot-sourced independently of `Modules/Private` load order (see
    AzureScout.psm1), and the legacy function's un-guarded property accesses on its own
    `$Token`/response objects predate this codebase's StrictMode-everywhere convention for
    `src/`. The HTTP call sequence, endpoints, and API versions are otherwise identical to
    the legacy implementation.

    Uses the caller's ambient Az context token (`Get-AzAccessToken`), same as
    `Import-Governance` and the legacy function -- no separate authentication path.
#>
function Get-ScoutApiResources {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '',
        Justification = 'Public function name is load-bearing across tests, docs, and manifests; renaming is an API break out of scope for a lint-only pass.')]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [object[]] $Subscriptions,
        [ValidateSet('AzureCloud', 'AzureUSGovernment', 'AzureChinaCloud')]
        [string] $AzureEnvironment = 'AzureCloud',
        [switch] $SkipPolicy,
        # AB#6755. The assessment collect pass needs this function for exactly two of its seven
        # calls -- the policy and policy-set DEFINITIONS that Get-ScoutTenantWideResource turns
        # into envelopes. The other five (resource health, managed identities, advisor score,
        # reservation recommendations, and the policyStates summarize POST) feed inventory
        # report collectors that an assessment run never renders, so paying for them there
        # would be five wasted round-trips and a second of pacing sleep per subscription.
        # Mutually exclusive with -SkipPolicy, which suppresses the very calls this keeps.
        [switch] $DefinitionsOnly,
        # Get-ScoutRawInventory already owns user-assigned identities through the Resource Graph
        # resources table. Its full inventory path sets this switch so the REST sweep does not
        # issue a duplicate request or return rows that would be appended twice.
        [switch] $SkipManagedIdentities,
        # Issue #102. -DefinitionsOnly skips the advisor score along with the other inventory-report
        # inputs, but the Advisor score is not only a report input: `management.advisorScores` feeds
        # ADVISOR-SC-01, and a combined run reads it while an assessment-only run did not, so the
        # rule read Not assessed instead of Fail. This adds that one GET per subscription to a
        # -DefinitionsOnly sweep. It has no effect without -DefinitionsOnly (the full sweep reads it).
        [switch] $IncludeAdvisorScore
    )

    if ($DefinitionsOnly -and $SkipPolicy) {
        throw 'Get-ScoutApiResources: -DefinitionsOnly and -SkipPolicy cannot be combined -- together they would issue no calls at all.'
    }

    $managementHost = switch ($AzureEnvironment) {
        'AzureCloud'         { 'management.azure.com' }
        'AzureUSGovernment'  { 'management.usgovcloudapi.net' }
        'AzureChinaCloud'    { 'management.chinacloudapi.cn' }
    }

    try {
        $token = Get-AzAccessToken -AsSecureString -InformationAction SilentlyContinue -WarningAction SilentlyContinue
        $tokenPlainText = $token.Token | ConvertFrom-SecureString -AsPlainText
        $headers = @{ Authorization = "Bearer $tokenPlainText" }
    }
    catch {
        Write-Warning "Get-ScoutApiResources: could not acquire an access token -- skipping all REST calls: $($_.Exception.Message)"
        return @()
    }

    # Long enough for the built-in policy catalog pages; short enough that a stalled connection
    # is retried instead of waiting for the remote host to drop it.
    $requestTimeoutSeconds = 120

    # How the LAST Invoke-ScoutApiCall ended. A hashtable so the nested function can set it (a plain
    # variable assigned in a nested function would be a new local); read straight after each call.
    $apiCallOutcome = @{ Status = 'Answered' }

    function Get-ScoutApiStatusCode {
        param([Parameter(Mandatory)] [System.Management.Automation.ErrorRecord] $ErrorRecord)

        $responseProperty = $ErrorRecord.Exception.PSObject.Properties['Response']
        if ($responseProperty -and $null -ne $responseProperty.Value) {
            $statusProperty = $responseProperty.Value.PSObject.Properties['StatusCode']
            if ($statusProperty -and $null -ne $statusProperty.Value) {
                try { return [int] $statusProperty.Value } catch { return $null }
            }
        }

        if ($ErrorRecord.Exception.Data -and $ErrorRecord.Exception.Data.Contains('StatusCode')) {
            try { return [int] $ErrorRecord.Exception.Data['StatusCode'] } catch { return $null }
        }
        return $null
    }

    function Test-ScoutApiTransportError {
        param([Parameter(Mandatory)] [System.Management.Automation.ErrorRecord] $ErrorRecord)

        for ($exception = $ErrorRecord.Exception; $null -ne $exception; $exception = $exception.InnerException) {
            if ($exception -is [System.Net.Http.HttpRequestException] -or
                $exception -is [System.IO.IOException] -or
                $exception -is [System.Net.Sockets.SocketException] -or
                $exception -is [System.TimeoutException] -or
                $exception -is [System.Threading.Tasks.TaskCanceledException]) {
                return $true
            }
        }
        return [string]$ErrorRecord.Exception.Message -match '(?i)transport connection|forcibly closed|error occurred while sending the request|timed out|HttpClient\.Timeout|operation was canceled|connection (was )?(closed|reset|aborted)'
    }

    function Get-ScoutApiRetryDelayMilliseconds {
        param(
            [Parameter(Mandatory)] [System.Management.Automation.ErrorRecord] $ErrorRecord,
            [Parameter(Mandatory)] [int] $Attempt
        )

        $retryAfter = $null
        if ($ErrorRecord.Exception.Data -and $ErrorRecord.Exception.Data.Contains('RetryAfter')) {
            $retryAfter = $ErrorRecord.Exception.Data['RetryAfter']
        }

        $responseProperty = $ErrorRecord.Exception.PSObject.Properties['Response']
        if ($null -eq $retryAfter -and $responseProperty -and $null -ne $responseProperty.Value) {
            $headersProperty = $responseProperty.Value.PSObject.Properties['Headers']
            if ($headersProperty -and $null -ne $headersProperty.Value) {
                try {
                    $retryAfter = @($headersProperty.Value.GetValues('Retry-After'))[0]
                }
                catch {
                    $retryAfterProperty = $headersProperty.Value.PSObject.Properties['Retry-After']
                    if ($retryAfterProperty) { $retryAfter = $retryAfterProperty.Value }
                }
            }
        }

        if ($null -ne $retryAfter) {
            $retryAfterSeconds = 0
            if ([int]::TryParse([string] $retryAfter, [ref] $retryAfterSeconds)) {
                return [math]::Min(60000, [math]::Max(0, $retryAfterSeconds * 1000))
            }
            $retryAfterDate = [datetimeoffset]::MinValue
            if ([datetimeoffset]::TryParse([string] $retryAfter, [ref] $retryAfterDate)) {
                return [math]::Min(60000, [math]::Max(0, [int] ($retryAfterDate - [datetimeoffset]::UtcNow).TotalMilliseconds))
            }
        }

        $exponentialDelay = 500 * [math]::Pow(2, $Attempt)
        $jitter = Get-Random -Minimum 0 -Maximum 251
        return [math]::Min(30000, [int] ($exponentialDelay + $jitter))
    }

    function Invoke-ScoutApiCall {
        param(
            [string] $Uri,
            [string] $Method = 'GET',
            [string] $FieldName,
            [string] $SubscriptionName,
            [switch] $NotFoundIsEmpty
        )
        $apiCallOutcome.Status = 'Answered'
        try {
            $values = [System.Collections.Generic.List[object]]::new()
            $currentUri = $Uri
            $currentMethod = $Method
            $pageNumber = 0

            while ($currentUri) {
                $response = $null
                for ($attempt = 0; $attempt -le 3; $attempt++) {
                    try {
                        $request = @{
                            Uri         = $currentUri
                            Headers     = $headers
                            Method      = $currentMethod
                            ErrorAction = 'Stop'
                        }
                        $statusCode = $null
                        $invokeRestCommand = Get-Command Invoke-RestMethod
                        # Invoke-RestMethod waits forever by default. Live 2026-11-23: stalled
                        # connections held one read for about five minutes each before the remote
                        # host closed them, so 20 subscriptions took 49 minutes instead of 3.
                        if ($invokeRestCommand.Parameters.ContainsKey('TimeoutSec')) {
                            $request.TimeoutSec = $requestTimeoutSeconds
                        }
                        if ($NotFoundIsEmpty -and $invokeRestCommand.Parameters.ContainsKey('SkipHttpErrorCheck') -and $invokeRestCommand.Parameters.ContainsKey('StatusCodeVariable')) {
                            $request.SkipHttpErrorCheck = $true
                            $request.StatusCodeVariable = 'statusCode'
                        }
                        $response = Invoke-RestMethod @request
                        if ($NotFoundIsEmpty -and $statusCode -eq 404) { return $null }
                        if ($null -ne $statusCode -and ($statusCode -lt 200 -or $statusCode -ge 300)) {
                            throw "ARM returned HTTP $statusCode"
                        }
                        break
                    }
                    catch {
                        $statusCode = Get-ScoutApiStatusCode -ErrorRecord $_
                        $isTransient = $statusCode -in @(408, 429) -or ($null -ne $statusCode -and $statusCode -ge 500 -and $statusCode -le 599)
                        # A dropped or timed-out connection has no status code. It was not retried,
                        # so the field was left empty for that subscription.
                        $isTransport = $null -eq $statusCode -and (Test-ScoutApiTransportError -ErrorRecord $_)
                        if (-not ($isTransient -or $isTransport) -or $attempt -ge 3) { throw }

                        $delayMilliseconds = Get-ScoutApiRetryDelayMilliseconds -ErrorRecord $_ -Attempt $attempt
                        $reason = if ($isTransport) { "a connection error ($($_.Exception.Message))" } else { "HTTP $statusCode" }
                        Write-Verbose "Get-ScoutApiResources: '$FieldName' received $reason for subscription '$SubscriptionName'; retrying in $delayMilliseconds ms (attempt $($attempt + 2) of 4)."
                        Start-Sleep -Milliseconds $delayMilliseconds
                    }
                }

                if ($null -eq $response) { $apiCallOutcome.Status = 'Failed'; return $null }
                # An ARM envelope always carries `value`, but a provider that is not registered can
                # answer with a bare object. v1 read `.value` with StrictMode off, so an absent
                # property was $null rather than a crash; keep that.
                if (-not $response.PSObject.Properties['value']) { return $null }
                $value = $response.value
                if ($null -eq $value) { return $null }

                $nextLinkProperty = $response.PSObject.Properties['nextLink']
                $hasNextLink = $currentMethod -eq 'GET' -and $nextLinkProperty -and $nextLinkProperty.Value
                # A single-page response must retain the exact wire shape. In particular, the
                # policyStates summarize POST returns one object whose `policyAssignments` member
                # is consumed directly; wrapping that object in an array breaks the established
                # PolicyAssign contract. Only paged GET lists need aggregation.
                if ($pageNumber -eq 0 -and -not $hasNextLink) { return , $value }

                foreach ($item in @($value)) { $values.Add($item) }
                if ($hasNextLink) {
                    $currentUri = [string] $nextLinkProperty.Value
                    $currentMethod = 'GET'
                    $pageNumber++
                }
                else {
                    $currentUri = $null
                }
            }

            # Comma operator preserves the array shape even for one returned row.
            return , @($values)
        }
        catch {
            Write-Verbose "Get-ScoutApiResources: '$FieldName' failed for subscription '$SubscriptionName' -- leaving it `$null and continuing: $($_.Exception.Message)"
            $apiCallOutcome.Status = 'Failed'
            return $null
        }
    }

    $resourceHealthSince = (Get-Date).AddMonths(-6)

    # See the policy block in the subscription loop below.
    $builtInPolicyCatalogRead = $false
    $builtInPolicySetCatalogRead = $false
    # Azure accepts `policyType eq 'Custom'` here. The `-eq` spelling shown in the REST reference
    # is rejected with HTTP 400 UnsupportedFilter (verified against a live tenant 2026-11-13).
    $customPolicyFilter = '&$filter=' + [uri]::EscapeDataString("policyType eq 'Custom'")

    function Select-ScoutCustomPolicyRow {
        # Keeps only customer-authored definitions. This is the guarantee; the server-side
        # $filter above is the optimisation, so the result is correct even if a cloud ignores it.
        # $null (the call failed) stays $null so the failure is still visible downstream.
        param($Row)
        if ($null -eq $Row) { return $null }
        $kept = @(@($Row) | Where-Object {
            if ($null -eq $_) { return $false }
            $properties = if ($_.PSObject.Properties['properties']) { $_.properties } else { $null }
            $policyType = if ($properties -and $properties.PSObject.Properties['policyType']) { [string]$properties.policyType } else { '' }
            $policyType -notin @('BuiltIn', 'Static')
        })
        return , $kept
    }

    $apiSweepPosition = 0
    $apiSweepTotal = @($Subscriptions).Count
    $apiSweepCanReport = Get-Command Update-ScoutRunProgressCount -ErrorAction SilentlyContinue
    $results = foreach ($subscription in $Subscriptions) {
        $subId   = $subscription.id
        $subName = if ($subscription.PSObject.Properties['name']) { $subscription.name } else { $subId }
        $base    = "https://$managementHost/subscriptions/$subId/providers"

        # Host output, in a src/ library function, deliberately: this loop issues up to seven
        # sequential REST calls per subscription with rate-limit sleeps between them, so on a
        # large tenant it is minutes of apparent silence. The legacy function printed this
        # exact line per subscription and AB#5648 preserves it rather than making the run look
        # hung. It is the only Write-Host under src/.
        #
        # AB#6755: a -DefinitionsOnly sweep is two fast GETs, not seven paced calls, and it runs
        # inside an assessment collect that prints its own progress. Announcing it per
        # subscription would be new console noise for a pass that is not slow enough to need it.
        if ($DefinitionsOnly) {
            Write-Verbose "Get-ScoutApiResources: reading policy definitions for subscription '$subName'."
        }
        else {
            # Said plainly: this is not a second inventory. Discovery (Resource Graph) is long done;
            # this step reads per-subscription data Resource Graph does not hold (#110 follow-up --
            # "Running API Inventory" read as if the whole inventory was starting again).
            $apiSweepPosition++
            Write-Host ('Reading subscription details ({0} of {1}: health events, identities, Advisor score, reservations, policy compliance): ' -f $apiSweepPosition, $apiSweepTotal) -NoNewline
            Write-Host $subName -ForegroundColor Cyan
            if ($null -ne $apiSweepCanReport) {
                Update-ScoutRunProgressCount -Done ($apiSweepPosition - 1) -Total $apiSweepTotal -Unit 'subscriptions' -What 'subscription details'
            }
        }

        $fieldStatus                = [ordered]@{}
        $resourceHealth             = $null
        $managedIdentities          = $null
        $advisorScore               = $null
        $reservationRecommendations = $null
        $arcSites                   = $null
        if (-not $DefinitionsOnly) {
            $resourceHealth = Invoke-ScoutApiCall -FieldName 'ResourceHealth' -SubscriptionName $subName `
                -Uri "$base/Microsoft.ResourceHealth/events?api-version=2022-10-01&queryStartTime=$resourceHealthSince"
            $fieldStatus['ResourceHealth'] = $apiCallOutcome.Status

            if (-not $SkipManagedIdentities) {
                $managedIdentities = Invoke-ScoutApiCall -FieldName 'ManagedIdentities' -SubscriptionName $subName `
                    -Uri "$base/Microsoft.ManagedIdentity/userAssignedIdentities?api-version=2023-01-31"
                $fieldStatus['ManagedIdentities'] = $apiCallOutcome.Status
            }

            $advisorScore = Invoke-ScoutApiCall -FieldName 'AdvisorScore' -SubscriptionName $subName `
                -Uri "$base/Microsoft.Advisor/advisorScore?api-version=2023-01-01" -NotFoundIsEmpty
            $fieldStatus['AdvisorScore'] = $apiCallOutcome.Status

            $reservationRecommendations = Invoke-ScoutApiCall -FieldName 'ReservationRecommendations' -SubscriptionName $subName `
                -Uri "$base/Microsoft.Consumption/reservationRecommendations?api-version=2023-05-01"
            $fieldStatus['ReservationRecommendations'] = $apiCallOutcome.Status

            # AB#6801: Microsoft.Edge/sites -- see the function synopsis for why this is a
            # per-subscription list rather than a per-parent ARM child sweep. Reader's `*/read`
            # wildcard covers `Microsoft.Edge/sites/read`; no new permission is required.
            $arcSites = Invoke-ScoutApiCall -FieldName 'ArcSites' -SubscriptionName $subName `
                -Uri "$base/Microsoft.Edge/sites?api-version=2024-02-01-preview"
            $fieldStatus['ArcSites'] = $apiCallOutcome.Status
        }
        elseif ($IncludeAdvisorScore) {
            $advisorScore = Invoke-ScoutApiCall -FieldName 'AdvisorScore' -SubscriptionName $subName `
                -Uri "$base/Microsoft.Advisor/advisorScore?api-version=2023-01-01" -NotFoundIsEmpty
            $fieldStatus['AdvisorScore'] = $apiCallOutcome.Status
        }

        $policyAssignments   = $null
        $policyDefinitions   = $null
        $policySetDefinitions = $null
        if (-not $SkipPolicy) {
            # The policyStates summarize POST is an inventory-report input, not a definition, so
            # -DefinitionsOnly skips it alongside the four above.
            if (-not $DefinitionsOnly) {
                $policyAssignments = Invoke-ScoutApiCall -Method 'POST' -FieldName 'PolicyAssignments' -SubscriptionName $subName `
                    -Uri "$base/Microsoft.PolicyInsights/policyStates/latest/summarize?api-version=2019-10-01"
                $fieldStatus['PolicyAssignments'] = $apiCallOutcome.Status
            }
            # Microsoft's built-in policy catalog is identical in every subscription of a tenant.
            # The unfiltered list returns that whole catalog (about 3,700 definitions and 190
            # initiatives) plus the subscription's own custom ones, so listing it per subscription
            # downloaded and stored the same catalog once for every subscription: a nine-
            # subscription tenant produced 33,291 definition rows of which 3,699 were distinct.
            # Read the catalog from the first subscription that answers, then ask every later
            # subscription for its custom definitions only.
            $setUri = "$base/Microsoft.Authorization/policySetDefinitions?api-version=2023-04-01"
            $definitionUri = "$base/Microsoft.Authorization/policyDefinitions?api-version=2023-04-01"

            if ($builtInPolicySetCatalogRead) {
                $policySetDefinitions = Invoke-ScoutApiCall -FieldName 'PolicySetDefinitions' -SubscriptionName $subName -Uri ($setUri + $customPolicyFilter)
                if ($null -eq $policySetDefinitions) {
                    $policySetDefinitions = Invoke-ScoutApiCall -FieldName 'PolicySetDefinitions' -SubscriptionName $subName -Uri $setUri
                }
                $policySetDefinitions = Select-ScoutCustomPolicyRow -Row $policySetDefinitions
            }
            else {
                $policySetDefinitions = Invoke-ScoutApiCall -FieldName 'PolicySetDefinitions' -SubscriptionName $subName -Uri $setUri
                if ($null -ne $policySetDefinitions) { $builtInPolicySetCatalogRead = $true }
            }
            $fieldStatus['PolicySetDefinitions'] = $apiCallOutcome.Status

            if ($builtInPolicyCatalogRead) {
                $policyDefinitions = Invoke-ScoutApiCall -FieldName 'PolicyDefinitions' -SubscriptionName $subName -Uri ($definitionUri + $customPolicyFilter)
                if ($null -eq $policyDefinitions) {
                    $policyDefinitions = Invoke-ScoutApiCall -FieldName 'PolicyDefinitions' -SubscriptionName $subName -Uri $definitionUri
                }
                $policyDefinitions = Select-ScoutCustomPolicyRow -Row $policyDefinitions
            }
            else {
                $policyDefinitions = Invoke-ScoutApiCall -FieldName 'PolicyDefinitions' -SubscriptionName $subName -Uri $definitionUri
                if ($null -ne $policyDefinitions) { $builtInPolicyCatalogRead = $true }
            }
            $fieldStatus['PolicyDefinitions'] = $apiCallOutcome.Status
        }

        [pscustomobject]@{
            Subscription                = $subId
            ResourceHealth              = $resourceHealth
            ManagedIdentities           = $managedIdentities
            AdvisorScore                = $advisorScore
            ReservationRecommendations  = $reservationRecommendations
            ArcSites                    = $arcSites
            PolicyAssignments           = $policyAssignments
            PolicyDefinitions           = $policyDefinitions
            PolicySetDefinitions        = $policySetDefinitions
            FieldStatus                 = [pscustomobject]$fieldStatus
        }
    }

    return @($results)
}
