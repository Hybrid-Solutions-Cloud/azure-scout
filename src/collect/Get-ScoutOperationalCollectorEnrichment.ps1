#Requires -Version 7.0
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if (-not (Get-Command Invoke-ScoutDiagnosticOperation -ErrorAction SilentlyContinue)) { . (Join-Path $PSScriptRoot '../Write-AZTIRunLog.ps1') }
if (-not (Get-Command Get-ScoutHttpFailure -ErrorAction SilentlyContinue)) { . (Join-Path $PSScriptRoot '../Get-ScoutHttpFailure.ps1') }

# Cost Management sends its throttle wait in its own headers, not in Retry-After.
$script:ScoutRetryAfterHeaderNames = @(
    'Retry-After'
    'x-ms-ratelimit-microsoft.costmanagement-qpu-retry-after'
    'x-ms-ratelimit-microsoft.costmanagement-entity-retry-after'
    'x-ms-ratelimit-microsoft.costmanagement-tenant-retry-after'
    'x-ms-ratelimit-microsoft.costmanagement-clienttype-retry-after'
)

<#
.SYNOPSIS
    Prefetch live operational data used by legacy inventory collectors.

.DESCRIPTION
    Produces stable synthetic envelopes for collectors that currently make ARM or Az cmdlet calls
    inside a row loop.  This is intentionally an isolated collect-phase capability: it does not
    yet alter raw-inventory integration, collector scripts, or definitions.

    A failed request is recorded on only its owning parent envelope.  Other parents and datasets
    continue.  Payloads are retained as returned (rather than prematurely shaping report fields),
    so the subsequent definition migration has one auditable source contract.

.OUTPUTS
    Typed envelopes: AZSC/Operational/VirtualMachine, AZSC/Operational/VMOperationalData,
    AZSC/Operational/ArcServerOperationalData, AZSC/Operational/ARCServers,
    AZSC/Operational/StorageAccount, AZSC/Operational/NetworkInterface, and
    AZSC/Management/SubscriptionEnrichment.
#>
function Get-ScoutOperationalCollectorEnrichment {
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [object[]]$Resources,

        [Parameter()]
        [AllowEmptyCollection()]
        [object[]]$Subscriptions = @(),

        [Parameter()]
        [AllowNull()]
        [System.Collections.IList]$CollectionHealth,

        [switch]$IncludeProviderResourceDetails
    )

    function Get-ScoutValue {
        param([AllowNull()]$InputObject, [Parameter(Mandatory)][string[]]$Name)
        if ($null -eq $InputObject) { return $null }
        foreach ($Candidate in $Name) {
            if ($InputObject -is [System.Collections.IDictionary]) {
                foreach ($Key in $InputObject.Keys) {
                    if ([string]$Key -ieq $Candidate) { return $InputObject[$Key] }
                }
            }
            $Property = $InputObject.PSObject.Properties[$Candidate]
            if ($null -ne $Property) { return $Property.Value }
        }
        return $null
    }

    function Get-ScoutHeaderValue {
        # Reads one HTTP header from whatever shape the caller holds.
        #
        # Invoke-AzRestMethod returns Headers as System.Net.Http.Headers.HttpResponseHeaders,
        # which is enumerable. Returning it from a PowerShell function unrolls it into an array of
        # key/value pairs, and a property lookup on that array finds nothing. That is how every
        # 202 Accepted answer was reported as "without a Location or Azure-AsyncOperation header"
        # while the Location header was plainly present, so no effective NSG or effective route
        # lookup ever completed. Headers are therefore read here, never passed back through a
        # function return, and every shape (typed headers, dictionary, unrolled pairs) is handled.
        param([AllowNull()]$Headers, [Parameter(Mandatory)][string[]]$Name)
        if ($null -eq $Headers) { return $null }
        foreach ($candidate in $Name) {
            if ($Headers -is [System.Net.Http.Headers.HttpHeaders]) {
                $values = $null
                if ($Headers.TryGetValues($candidate, [ref]$values)) {
                    $first = @($values) | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) } | Select-Object -First 1
                    if ($first) { return [string]$first }
                }
                continue
            }
            if ($Headers -is [System.Collections.IDictionary]) {
                foreach ($key in $Headers.Keys) {
                    if ([string]$key -ine $candidate) { continue }
                    $value = $Headers[$key]
                    if ($value -is [System.Collections.IEnumerable] -and $value -isnot [string]) { $value = @($value) | Select-Object -First 1 }
                    if (-not [string]::IsNullOrWhiteSpace([string]$value)) { return [string]$value }
                }
                continue
            }
            foreach ($entry in @($Headers)) {
                if ($null -eq $entry) { continue }
                $keyProperty = $entry.PSObject.Properties['Key']
                $valueProperty = $entry.PSObject.Properties['Value']
                if ($keyProperty -and $valueProperty) {
                    if ([string]$keyProperty.Value -ine $candidate) { continue }
                    $value = $valueProperty.Value
                    if ($value -is [System.Collections.IEnumerable] -and $value -isnot [string]) { $value = @($value) | Select-Object -First 1 }
                    if (-not [string]::IsNullOrWhiteSpace([string]$value)) { return [string]$value }
                    continue
                }
                $direct = $entry.PSObject.Properties[$candidate]
                if ($direct -and -not [string]::IsNullOrWhiteSpace([string]$direct.Value)) { return [string]$direct.Value }
            }
        }
        return $null
    }

    function Get-ScoutResponseHeader {
        param([AllowNull()]$Response, [Parameter(Mandatory)][string[]]$Name)
        if ($null -eq $Response) { return $null }
        if ($Response -is [System.Collections.IDictionary]) {
            foreach ($key in $Response.Keys) {
                if ([string]$key -ieq 'Headers') { return Get-ScoutHeaderValue -Headers $Response[$key] -Name $Name }
            }
            return $null
        }
        $headersProperty = $Response.PSObject.Properties['Headers']
        if ($null -eq $headersProperty) { return $null }
        return Get-ScoutHeaderValue -Headers $headersProperty.Value -Name $Name
    }
    function Get-ScoutUniqueResource {
        param([AllowEmptyCollection()][object[]]$InputRows)
        $seen = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        foreach ($inputRow in @($InputRows)) {
            if ($null -eq $inputRow) { continue }
            $resourceId = [string](Get-ScoutValue $inputRow @('id', 'ID'))
            if ([string]::IsNullOrWhiteSpace($resourceId) -or -not $seen.Add($resourceId)) { continue }
            $inputRow
        }
    }

    $VirtualMachines = @(Get-ScoutUniqueResource -InputRows @($Resources | Where-Object { (Get-ScoutValue $_ @('type', 'TYPE')) -ieq 'microsoft.compute/virtualmachines' }))
    $ArcMachines = @(Get-ScoutUniqueResource -InputRows @($Resources | Where-Object { (Get-ScoutValue $_ @('type', 'TYPE')) -ieq 'microsoft.hybridcompute/machines' }))
    $StorageAccounts = @(Get-ScoutUniqueResource -InputRows @($Resources | Where-Object { (Get-ScoutValue $_ @('type', 'TYPE')) -ieq 'microsoft.storage/storageaccounts' }))
    $NetworkInterfaces = @(Get-ScoutUniqueResource -InputRows @($Resources | Where-Object { (Get-ScoutValue $_ @('type', 'TYPE')) -ieq 'microsoft.network/networkinterfaces' }))
    $VirtualMachinesBySubscription = @($VirtualMachines | Group-Object { [string](Get-ScoutValue $_ @('subscriptionId')) })
    $ArcMachinesBySubscription = @($ArcMachines | Group-Object { [string](Get-ScoutValue $_ @('subscriptionId')) })
    $VmSubscriptionCount = @($VirtualMachines | ForEach-Object { [string](Get-ScoutValue $_ @('subscriptionId')) } | Where-Object { $_ } | Sort-Object -Unique).Count
    $VmCostBatchCount = @($VirtualMachinesBySubscription | ForEach-Object { [Math]::Ceiling($_.Count / 100.0) } | Measure-Object -Sum).Sum
    $ArcCostBatchCount = @($ArcMachinesBySubscription | ForEach-Object { [Math]::Ceiling($_.Count / 100.0) } | Measure-Object -Sum).Sum
    $ProgressState = @{
        Planned  = (($VirtualMachines.Count * 3) + $VmSubscriptionCount + $VmCostBatchCount +
                    $ArcMachines.Count + $ArcCostBatchCount + ($NetworkInterfaces.Count * 2))
        Completed = 0
        Failed    = 0
        Started   = [System.Diagnostics.Stopwatch]::StartNew()
    }
    $OperationalHealthDatasets = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)

    function Add-ScoutOperationalHealth {
        param(
            [Parameter(Mandatory)][string]$Dataset,
            [Parameter(Mandatory)][string]$Reason,
            [AllowNull()][string]$ParentId,
            [AllowNull()][string]$ResourceType,
            [AllowNull()][string]$Collector,
            [string]$Status = 'Unavailable'
        )
        $healthKey = "$Dataset|$ParentId"
        if ($null -eq $CollectionHealth -or -not $OperationalHealthDatasets.Add($healthKey)) { return }

        $ownership = if ($Dataset -like 'VirtualMachine.*') {
            [pscustomobject]@{ ResourceType = 'AZSC/Operational/VirtualMachine'; Collector = 'Compute/VirtualMachine' }
        }
        elseif ($Dataset -like 'ARCServers.*') {
            [pscustomobject]@{ ResourceType = 'AZSC/Operational/ARCServers'; Collector = 'Hybrid/ARCServers' }
        }
        elseif ($Dataset -like 'StorageAccounts.*' -and $Dataset -ne 'StorageAccounts.RestoreSubscriptionContext') {
            [pscustomobject]@{ ResourceType = 'AZSC/Operational/StorageAccount'; Collector = 'Storage/StorageAccounts' }
        }
        elseif ($Dataset -like 'NetworkInterface.*') {
            [pscustomobject]@{ ResourceType = 'microsoft.network/networkinterfaces'; Collector = 'Networking/NetworkInterface' }
        }
        elseif ($Dataset -like 'AllSubscriptions.*') {
            [pscustomobject]@{ ResourceType = 'AZSC/Management/SubscriptionEnrichment'; Collector = 'Management/AllSubscriptions' }
        }
        elseif ($ResourceType -and $Collector) {
            [pscustomobject]@{ ResourceType = $ResourceType; Collector = $Collector }
        }
        else { $null }
        if ($null -eq $ownership) { return }

        [void]$CollectionHealth.Add([pscustomobject]@{
                Dataset       = "Operational/$Dataset"
                Source        = 'Operational enrichment'
                SourceDataset = $Dataset
                Status        = $Status
                Reason        = $Reason
                ResourceTypes = @($ownership.ResourceType)
                Collectors     = @($ownership.Collector)
                ResourceIds    = @($ParentId | Where-Object { $_ })
            })
    }

    function Write-ScoutOperationalDetail {
        param(
            [Parameter(Mandatory)][ValidateSet('DEBUG', 'VERBOSE')][string]$Level,
            [Parameter(Mandatory)][string]$Message
        )
        if (Get-Command Write-AZSCLog -ErrorAction SilentlyContinue) {
            Write-AZSCLog -Level $Level -Message $Message
        }
    }

    # The run's top progress line (Write-ScoutProgress.ps1); absent when this file is loaded on its own.
    $RunProgressCommand = Get-Command Update-ScoutRunProgressCount -ErrorAction SilentlyContinue

    function Start-ScoutOperationalRequest {
        param([Parameter(Mandatory)][string]$Dataset, [switch]$Dynamic)
        if ($Dynamic.IsPresent) { $ProgressState.Planned++ }
        Write-ScoutOperationalDetail -Level DEBUG -Message (
            'Operational request started: dataset={0}; ordinal={1}; planned={2}' -f
                $Dataset, ($ProgressState.Completed + 1), $ProgressState.Planned
        )
        return [System.Diagnostics.Stopwatch]::StartNew()
    }

    function Complete-ScoutOperationalRequest {
        param(
            [Parameter(Mandatory)][string]$Dataset,
            [Parameter(Mandatory)][System.Diagnostics.Stopwatch]$Timer,
            [Parameter(Mandatory)][ValidateSet('Success', 'Failed', 'NotConfigured', 'NotSupported', 'OperationInProgress')][string]$Status,
            [int]$Attempts = 1
        )
        $Timer.Stop()
        $ProgressState.Completed++
        if ($Status -in @('Failed', 'OperationInProgress')) { $ProgressState.Failed++ }
        $denominator = [Math]::Max(1, [int]$ProgressState.Planned)
        $percent = [Math]::Min(99, [int](100 * $ProgressState.Completed / $denominator))
        $progressStatus = 'Operational enrichment: {0}/{1} requests; {2} unavailable' -f
            $ProgressState.Completed, $ProgressState.Planned, $ProgressState.Failed
        if (Get-Command Write-ScoutProgress -ErrorAction SilentlyContinue) {
            Write-ScoutProgress -Id 3 -ParentId 2 -Activity 'Operational enrichment' `
                -Status $progressStatus -PercentComplete $percent
        }
        else {
            Write-Progress -Id 3 -ParentId 2 -Activity 'Operational enrichment' `
                -Status $progressStatus -PercentComplete $percent
        }
        if ($null -ne $RunProgressCommand) {
            Update-ScoutRunProgressCount -Done $ProgressState.Completed -Total $ProgressState.Planned -What $Dataset
        }
        Write-ScoutOperationalDetail -Level VERBOSE -Message (
            'Operational request finished: dataset={0}; status={1}; attempts={2}; elapsed={3}; completed={4}; planned={5}; unavailable={6}' -f
                $Dataset, $Status, $Attempts, $Timer.Elapsed.ToString('dd\:hh\:mm\:ss\.fff'),
                $ProgressState.Completed, $ProgressState.Planned, $ProgressState.Failed
        )
    }

    function Invoke-ScoutOperationalTrackedCommand {
        param(
            [Parameter(Mandatory)][string]$Dataset,
            [Parameter(Mandatory)][scriptblock]$Operation,
            [Parameter()][AllowNull()][string]$QuietUnsupportedPattern
        )
        $timer = Start-ScoutOperationalRequest -Dataset $Dataset -Dynamic
        try {
            # With a known "not supported" answer to expect, the raw failure is logged at INFO; the catch
            # below and the caller decide what it means (a real failure still becomes a warning and
            # Unavailable health). Without one it stays ERROR, as before.
            $failureLevel = if ([string]::IsNullOrWhiteSpace($QuietUnsupportedPattern)) { 'ERROR' } else { 'INFO' }
            $result = Invoke-ScoutDiagnosticOperation -FailureLevel $failureLevel -Operation $Operation
            Complete-ScoutOperationalRequest -Dataset $Dataset -Timer $timer -Status Success
            return $result
        }
        catch {
            if (-not [string]::IsNullOrWhiteSpace($QuietUnsupportedPattern) -and
                $_.Exception.Message -match $QuietUnsupportedPattern) {
                Complete-ScoutOperationalRequest -Dataset $Dataset -Timer $timer -Status NotSupported
                throw
            }
            Complete-ScoutOperationalRequest -Dataset $Dataset -Timer $timer -Status Failed
            Add-ScoutOperationalHealth -Dataset $Dataset -Reason $_.Exception.Message
            throw
        }
    }

    Write-ScoutOperationalDetail -Level DEBUG -Message (
        'Operational enrichment plan: virtualMachines={0}; arcMachines={1}; storageAccounts={2}; networkInterfaces={3}; subscriptions={4}; minimumRequests={5}' -f
            $VirtualMachines.Count, $ArcMachines.Count, $StorageAccounts.Count, $NetworkInterfaces.Count, @($Subscriptions).Count, $ProgressState.Planned
    )
    $progressStatus = 'Operational enrichment planned: {0} VM; {1} Arc; {2} storage; {3} NIC' -f
        $VirtualMachines.Count, $ArcMachines.Count, $StorageAccounts.Count, $NetworkInterfaces.Count
    if (Get-Command Write-ScoutProgress -ErrorAction SilentlyContinue) {
        Write-ScoutProgress -Id 3 -ParentId 2 -Activity 'Operational enrichment' `
            -Status $progressStatus -PercentComplete 0
    }
    else {
        Write-Progress -Id 3 -ParentId 2 -Activity 'Operational enrichment' `
            -Status $progressStatus -PercentComplete 0
    }

    # Datasets whose denial has already been warned about once this run.
    $OperationalDeniedWarned = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)

    function Register-ScoutOperationalDenied {
        <#
            A 403 AuthorizationFailed is a permission the identity does not hold, not a fault. Seen live:
            every NIC effective-routes and effective-NSG read (238 NICs x 2) was denied, because those
            are POST actions -- Microsoft.Network/networkInterfaces/effectiveRouteTable/action and
            .../effectiveNetworkSecurityGroups/action -- which Reader's */read does not include. It was
            476 warnings and 476 "unavailable" requests. Now: NotAssessed in collection health naming the
            refused action, and one warning per dataset for the whole run.
        #>
        param(
            [Parameter(Mandatory)][string]$Dataset,
            [AllowNull()][string]$ParentId,
            [Parameter(Mandatory)][string]$Message,
            [Parameter(Mandatory)][System.Diagnostics.Stopwatch]$Timer,
            [int]$Attempts = 1
        )
        $action = if ($Message -match "(?i)perform action '([^']+)'") { $Matches[1] } else { $null }
        $reason = if ($action) {
            "Not assessed: the identity does not have permission for '$action' (HTTP 403). Grant a role that includes it to collect $Dataset."
        }
        else { "Not assessed: the identity was denied this read (HTTP 403). Grant a role that allows it to collect $Dataset." }
        Complete-ScoutOperationalRequest -Dataset $Dataset -Timer $Timer -Status NotSupported -Attempts $Attempts
        Add-ScoutOperationalHealth -Dataset $Dataset -Status NotAssessed -ParentId $ParentId -Reason $reason
        if ($OperationalDeniedWarned.Add($Dataset)) {
            Write-Warning "Get-ScoutOperationalCollectorEnrichment: $Dataset is not assessed: $reason Further denials of $Dataset in this run are recorded in collection health without a warning."
        }
        return [PSCustomObject]@{ __AZSCStatus = 'NotAssessed'; Reason = $reason }
    }

    function Invoke-ScoutOperationalArm {
        param(
            [Parameter(Mandatory)][string]$Dataset,
            [Parameter(Mandatory)][string]$ParentId,
            [Parameter(Mandatory)][string]$Path,
            [ValidateSet('GET', 'POST')][string]$Method = 'GET',
            [AllowNull()]$Payload,
            [ValidateRange(1, 6)][int]$MaxAttempts = 3,
            [switch]$PollAsync,
            # 404 on this dataset is an expected "not configured" state, not a failure -- do not warn.
            [switch]$QuietNotFound,
            [switch]$DynamicRequest
        )

        $requestTimer = Start-ScoutOperationalRequest -Dataset $Dataset -Dynamic:$DynamicRequest
        $Response = $null
        $apiVersionFallbackTried = $false
        for ($Attempt = 1; $Attempt -le $MaxAttempts; $Attempt++) {
            try {
                $Arguments = @{ Path = $Path; Method = $Method; ErrorAction = 'Stop' }
                if ($null -ne $Payload) { $Arguments['Payload'] = $Payload }
                $Response = Invoke-ScoutDiagnosticOperation -Operation { Invoke-AzRestMethod @Arguments }
                if ($null -eq $Response) { throw 'ARM returned no response.' }
                $Status = Get-ScoutValue -InputObject $Response -Name @('StatusCode')
                if ([int]$Status -eq 202 -and $PollAsync) {
                    $location = Get-ScoutResponseHeader -Response $Response -Name @('Location', 'Azure-AsyncOperation')
                    if ([string]::IsNullOrWhiteSpace($location)) {
                        throw 'ARM returned status 202 without a Location or Azure-AsyncOperation header.'
                    }
                    $pollComplete = $false
                    for ($pollAttempt = 1; $pollAttempt -le 30; $pollAttempt++) {
                        if ($pollAttempt -gt 1) { Start-Sleep -Milliseconds 1000 }
                        $pollArguments = @{ Method = 'GET'; ErrorAction = 'Stop' }
                        if ($location -match '^https?://') { $pollArguments['Uri'] = $location }
                        else { $pollArguments['Path'] = $location }
                        $Response = Invoke-ScoutDiagnosticOperation -Operation { Invoke-AzRestMethod @pollArguments }
                        if ($null -eq $Response) { throw 'ARM async status request returned no response.' }
                        $Status = Get-ScoutValue -InputObject $Response -Name @('StatusCode')
                        if ([int]$Status -eq 202) { continue }
                        $pollComplete = $true
                        break
                    }
                    if (-not $pollComplete) { throw 'ARM asynchronous request did not complete within 30 seconds.' }
                }
                if ($null -ne $Status -and ([int]$Status -lt 200 -or [int]$Status -ge 300)) {
                    $failure = Get-ScoutHttpFailure -Response $Response
                    $statusException = [System.InvalidOperationException]::new("ARM returned status $Status. $($failure.Summary)")
                    $statusException.Data['StatusCode'] = [int]$Status
                    $retryAfterHeader = Get-ScoutResponseHeader -Response $Response -Name $script:ScoutRetryAfterHeaderNames
                    if ($retryAfterHeader) { $statusException.Data['RetryAfter'] = $retryAfterHeader }
                    throw $statusException
                }
                $Content = Get-ScoutValue -InputObject $Response -Name @('Content')
                if ($Content -is [string]) {
                    if ([string]::IsNullOrWhiteSpace($Content)) {
                        Complete-ScoutOperationalRequest -Dataset $Dataset -Timer $requestTimer -Status Success -Attempts $Attempt
                        return $null
                    }
                    $result = ConvertFrom-ScoutTolerantJson -Json $Content
                    Complete-ScoutOperationalRequest -Dataset $Dataset -Timer $requestTimer -Status Success -Attempts $Attempt
                    return $result
                }
                Complete-ScoutOperationalRequest -Dataset $Dataset -Timer $requestTimer -Status Success -Attempts $Attempt
                return $Content
            }
            catch {
                $failure = Get-ScoutHttpFailure -ErrorRecord $_
                $Message = $failure.Summary
                $StatusCode = $failure.StatusCode

                if ($StatusCode -eq 404 -and $QuietNotFound) {
                    Complete-ScoutOperationalRequest -Dataset $Dataset -Timer $requestTimer -Status NotConfigured -Attempts $Attempt
                    return [PSCustomObject]@{ __AZSCStatus = 'NotConfigured' }
                }

                # 429 (rate limit), 409 (operation already in-flight/too-recent), and transient 5xx
                # all warrant a retry with backoff rather than an immediate hard failure.
                $Retryable = ($StatusCode -in 429, 409, 500, 502, 503, 504) -or
                    ($Message -match '(?i)InternalServerError|BadGateway|ServiceUnavailable|GatewayTimeout|TooManyRequests')
                if ($Retryable -and $Attempt -lt $MaxAttempts) {
                    $delayMilliseconds = 500 * $Attempt
                    $retryAfter = if ($_.Exception.Data -and $_.Exception.Data.Contains('RetryAfter')) {
                        $_.Exception.Data['RetryAfter']
                    }
                    elseif ($null -ne $Response) { Get-ScoutResponseHeader -Response $Response -Name $script:ScoutRetryAfterHeaderNames }
                    else { $null }
                    # A throttle needs seconds, not the half-second steps that suit a 5xx. Live
                    # 2026-11-23: Cost Management answered 429 to a VM cost query, the retries
                    # waited 0.5 s and 1 s, and the VM cost was lost (the run was Partial).
                    # Azure's own wait is used as given on the first retry. A throttle that is still
                    # there after it waits at least the doubling back-off: live 2026-11-24, Cost
                    # Management asked for 7, 9, 6 and 10 s, all four were honoured, and the Arc
                    # server cost was still lost after 2.4 minutes.
                    $retrySeconds = 0.0
                    $hasRetryAfter = $null -ne $retryAfter -and [double]::TryParse([string]$retryAfter, [ref]$retrySeconds)
                    if ($StatusCode -eq 429) {
                        $backoffMilliseconds = 5000 * [int][Math]::Pow(2, $Attempt - 1)
                        $delayMilliseconds = if (-not $hasRetryAfter) { $backoffMilliseconds }
                        elseif ($Attempt -le 1) { [int][Math]::Ceiling($retrySeconds * 1000) }
                        else { [Math]::Max($backoffMilliseconds, [int][Math]::Ceiling($retrySeconds * 1000)) }
                    }
                    elseif ($hasRetryAfter) {
                        $delayMilliseconds = [Math]::Max($delayMilliseconds, [int][Math]::Ceiling($retrySeconds * 1000))
                    }
                    $delayMilliseconds = [Math]::Min(60000, $delayMilliseconds)
                    Write-ScoutOperationalDetail -Level DEBUG -Message (
                        'Operational request retry: dataset={0}; attempt={1}; maximum={2}; delayMs={3}' -f
                            $Dataset, $Attempt, $MaxAttempts, $delayMilliseconds
                    )
                    Start-Sleep -Milliseconds $delayMilliseconds
                    continue
                }

                if ($StatusCode -eq 409) {
                    Write-Warning "Get-ScoutOperationalCollectorEnrichment: $Dataset for '$ParentId' still in progress (409) after $Attempt attempt(s)."
                    Complete-ScoutOperationalRequest -Dataset $Dataset -Timer $requestTimer -Status OperationInProgress -Attempts $Attempt
                    Add-ScoutOperationalHealth -Dataset $Dataset -Reason "The Azure operation remained in progress (HTTP 409) after $Attempt attempt(s)." -ParentId $ParentId
                    return [PSCustomObject]@{ __AZSCStatus = 'OperationInProgress' }
                }

                # The resource itself was deleted between discovery and this read: Resource Graph listed
                # it, ARM no longer has it. Seen live as 300+ provider-detail "failures" on a busy
                # tenant (short-lived Databricks public IPs and similar), each counted Unavailable.
                # A resource that no longer exists has nothing to read, so it is NotAssessed and says
                # why. Recognised when the request IS the resource's own GET, or when ARM's 404 names
                # the resource.
                $parentName = if ([string]::IsNullOrWhiteSpace($ParentId)) { '' } else { ($ParentId.TrimEnd('/') -split '/')[-1] }
                $requestIsParent = -not [string]::IsNullOrWhiteSpace($ParentId) -and
                    ($Path -split '\?', 2)[0].TrimEnd('/') -ieq $ParentId.TrimEnd('/')
                $messageNamesParent = $parentName -and $Message -match ("(?i)/" + [regex]::Escape($parentName) + "'")
                if ($StatusCode -eq 404 -and $Message -match '(?i)ResourceNotFound|Resource not found' -and ($requestIsParent -or $messageNamesParent)) {
                    $reason = "Not assessed: '$parentName' was deleted after discovery; there is nothing left to read."
                    Complete-ScoutOperationalRequest -Dataset $Dataset -Timer $requestTimer -Status NotSupported -Attempts $Attempt
                    Add-ScoutOperationalHealth -Dataset $Dataset -Status NotAssessed -ParentId $ParentId -Reason $reason
                    return [PSCustomObject]@{ __AZSCStatus = 'ParentDeleted'; Reason = $reason }
                }
                # #117: the resource's own GET answered a bare 404 with no error code at all ("ARM
                # returned status 404."). Seen live for Databricks scratch disks and NICs (short-lived)
                # and for virtualNetworks/.../networkGroupMemberships/default, which Resource Graph lists
                # but ARM does not serve. Either way there is nothing to read; it is not a failure.
                # A 404 that names a cause (bad API version, unregistered type) still falls through.
                if ($StatusCode -eq 404 -and $requestIsParent -and
                    $Message -notmatch '(?i)InvalidApiVersion|NoRegisteredApiVersion|supported api-versions|InvalidResourceType|NoRegisteredProviderFound|SubscriptionNotRegistered|MissingSubscriptionRegistration') {
                    $reason = "Not assessed: Azure Resource Manager has no record of '$parentName' (HTTP 404 on its own GET) -- removed after discovery, or a Resource Graph record ARM does not serve."
                    Complete-ScoutOperationalRequest -Dataset $Dataset -Timer $requestTimer -Status NotSupported -Attempts $Attempt
                    Add-ScoutOperationalHealth -Dataset $Dataset -Status NotAssessed -ParentId $ParentId -Reason $reason
                    return [PSCustomObject]@{ __AZSCStatus = 'ParentDeleted'; Reason = $reason }
                }

                if ($StatusCode -eq 403 -and $Message -match '(?i)AuthorizationFailed|does not have authorization') {
                    return Register-ScoutOperationalDenied -Dataset $Dataset -ParentId $ParentId -Message $Message -Timer $requestTimer -Attempts $Attempt
                }

                if ($Message -match 'NicMustBeAttachedToRunningVm') {
                    # The NIC is attached to a VM that is stopped or deallocated. Effective rules
                    # and routes exist only while the VM runs; that is the VM's state, not a failed
                    # read, so it is not a warning and does not make the run Partial.
                    $reason = 'Not applicable: effective NIC rules and routes exist only while the attached virtual machine is running; this VM is stopped or deallocated.'
                    Complete-ScoutOperationalRequest -Dataset $Dataset -Timer $requestTimer -Status NotSupported -Attempts $Attempt
                    Add-ScoutOperationalHealth -Dataset $Dataset -Status NotAssessed -ParentId $ParentId -Reason $reason
                    return [PSCustomObject]@{ __AZSCStatus = 'NotApplicable'; Reason = $reason }
                }

                if ($Message -match 'SubscriptionCostDisabled') {
                    # The billing account has cost visibility turned off for this subscription.
                    # That is a billing setting, not a fault and not something a role assignment
                    # can change, so it is recorded once as not applicable instead of warning on
                    # every scan.
                    Complete-ScoutOperationalRequest -Dataset $Dataset -Timer $requestTimer -Status NotSupported -Attempts $Attempt
                    Add-ScoutOperationalHealth -Dataset $Dataset -Status NotAssessed -ParentId $ParentId `
                        -Reason 'Not applicable: the billing account does not allow cost data to be viewed for this subscription (SubscriptionCostDisabled). No role assignment can enable it.'
                    return [PSCustomObject]@{ __AZSCError = $Message }
                }

                # A provider can list an API version before it is live in every region (live
                # 2026-11-24: storageAccounts '2026-12-01' advertised, refused in eastus). Azure's
                # refusal names the versions it does support there; retry once with the newest
                # stable one instead of losing the resource's detail.
                if (-not $apiVersionFallbackTried -and $StatusCode -in 400, 404 -and $Path -match '(?i)[?&]api-version=([^&]+)' -and
                    $Message -match "(?i)supported api-versions are '([^']+)'") {
                    $supported = @($Matches[1] -split ',\s*' | Where-Object { $_ })
                    $stableSupported = @($supported | Where-Object { $_ -notmatch '(?i)preview|beta|alpha|private' })
                    $fallbackVersion = @($(if ($stableSupported.Count) { $stableSupported } else { $supported }) | Sort-Object -Descending | Select-Object -First 1)
                    $currentVersion = [regex]::Match($Path, '(?i)[?&]api-version=([^&]+)').Groups[1].Value
                    if ($fallbackVersion.Count -gt 0 -and $fallbackVersion[0] -ne $currentVersion) {
                        $apiVersionFallbackTried = $true
                        $Path = $Path -replace '(?i)([?&]api-version=)[^&]+', ('${1}' + $fallbackVersion[0])
                        Write-ScoutOperationalDetail -Level DEBUG -Message ("Operational request api-version fallback: dataset={0}; from={1}; to={2}" -f $Dataset, $currentVersion, $fallbackVersion[0])
                        $Attempt--
                        continue
                    }
                }

                Write-Warning "Get-ScoutOperationalCollectorEnrichment: $Dataset failed for '$ParentId': $Message"
                Complete-ScoutOperationalRequest -Dataset $Dataset -Timer $requestTimer -Status Failed -Attempts $Attempt
                Add-ScoutOperationalHealth -Dataset $Dataset -Reason $Message -ParentId $ParentId
                return [PSCustomObject]@{ __AZSCError = $Message }
            }
        }
    }

    function ConvertFrom-ScoutTolerantJson {
        <#
            Some Azure responses (network interfaces, NSGs, public IPs, NAT gateways seen live) carry
            two keys that differ only in case. ConvertFrom-Json refuses the whole document ("keys
            with different casing"), so the resource's detail was lost and logged as a failure.
            Fall back to -AsHashtable, which accepts it, and rebuild objects keeping every key: a
            key that collides case-insensitively with an earlier one is kept as '<name>#2'.
        #>
        param([Parameter(Mandatory)][string]$Json)
        try { return ($Json | ConvertFrom-Json -ErrorAction Stop) }
        catch {
            if ([string]$_.Exception.Message -notmatch '(?i)different casing') { throw }
        }
        function ConvertTo-ScoutKeyPreservingObject {
            param($Value)
            if ($Value -is [System.Collections.IDictionary]) {
                $object = [pscustomobject]@{}
                foreach ($key in $Value.Keys) {
                    $name = [string]$key; $n = 1
                    while ($null -ne $object.PSObject.Properties[$name]) { $n++; $name = '{0}#{1}' -f $key, $n }
                    $object | Add-Member -NotePropertyName $name -NotePropertyValue (ConvertTo-ScoutKeyPreservingObject $Value[$key])
                }
                return $object
            }
            if ($Value -is [System.Collections.IList]) {
                return , @(foreach ($item in $Value) { ConvertTo-ScoutKeyPreservingObject $item })
            }
            return $Value
        }
        return (ConvertTo-ScoutKeyPreservingObject ($Json | ConvertFrom-Json -AsHashtable -ErrorAction Stop))
    }

    function Get-ScoutOperationalParallelGet {
        <#
            Fetches many independent ARM GETs concurrently (8 at a time, the same limit the
            Defender prefetch uses) and returns a map of path -> parsed response for the ones that
            answered 2xx. Anything that failed is simply absent, so the caller sends it through
            Invoke-ScoutOperationalArm, which owns retries, warnings and health records. No
            behaviour depends on this pass succeeding; it only removes waiting.
        #>
        param([AllowEmptyCollection()][string[]]$Paths)
        $results = @{}
        $unique = @($Paths | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Select-Object -Unique)
        if ($unique.Count -lt 2) { return $results }
        # When Invoke-AzRestMethod is not the real Az cmdlet (a test stub or mock), every request
        # must go through it, so this pass stays out of the way.
        $restCommand = Get-Command Invoke-AzRestMethod -ErrorAction SilentlyContinue
        if ($null -eq $restCommand -or $restCommand.CommandType -ne 'Cmdlet') { return $results }
        try {
            $armUrl = 'https://management.azure.com/'
            $context = Get-AzContext -ErrorAction SilentlyContinue
            if ($null -ne $context -and $null -ne $context.PSObject.Properties['Environment'] -and $null -ne $context.Environment -and
                $null -ne $context.Environment.PSObject.Properties['ResourceManagerUrl'] -and
                -not [string]::IsNullOrWhiteSpace([string]$context.Environment.ResourceManagerUrl)) {
                $armUrl = [string]$context.Environment.ResourceManagerUrl
            }
            $tokenParams = @{ ResourceUrl = $armUrl; AsSecureString = $true; ErrorAction = 'Stop'; WarningAction = 'SilentlyContinue' }
            if ($null -ne $context -and $null -ne $context.PSObject.Properties['Tenant'] -and $null -ne $context.Tenant -and
                -not [string]::IsNullOrWhiteSpace([string]$context.Tenant.Id)) { $tokenParams['TenantId'] = [string]$context.Tenant.Id }
            $token = Get-AzAccessToken @tokenParams
            $authorization = 'Bearer ' + ($token.Token | ConvertFrom-SecureString -AsPlainText)
        }
        catch {
            Write-ScoutOperationalDetail -Level VERBOSE -Message "Operational parallel fetch skipped, no ARM token: $($_.Exception.Message)"
            return $results
        }
        $baseUrl = $armUrl.TrimEnd('/')
        $timer = [System.Diagnostics.Stopwatch]::StartNew()
        try {
            $unique | ForEach-Object -ThrottleLimit 8 -Parallel {
                $path = $_
                $attempt = 0
                while ($true) {
                    try {
                        $response = Invoke-WebRequest -Uri ($using:baseUrl + $path) -Method GET -Headers @{ Authorization = $using:authorization } -TimeoutSec 120 -ErrorAction Stop
                        $content = if ($response.Content -is [byte[]]) { [System.Text.Encoding]::UTF8.GetString($response.Content) } else { [string]$response.Content }
                        $parsed = if ([string]::IsNullOrWhiteSpace($content)) { $null } else { $content | ConvertFrom-Json }
                        [pscustomobject]@{ Path = $path; Ok = $true; Value = $parsed }
                        break
                    }
                    catch {
                        $attempt++
                        $statusCode = 0
                        try { $statusCode = [int]$_.Exception.Response.StatusCode } catch { $statusCode = 0 }
                        $transient = $statusCode -in @(408, 429, 500, 502, 503, 504) -or
                            $_.Exception -is [System.Threading.Tasks.TaskCanceledException] -or
                            [string]$_.Exception.Message -match '(?i)timed out|Bad Gateway|Service Unavailable|Gateway Timeout'
                        if (-not $transient -or $attempt -ge 3) {
                            [pscustomobject]@{ Path = $path; Ok = $false; Value = $null }
                            break
                        }
                        Start-Sleep -Milliseconds (500 * $attempt)
                    }
                }
            } | ForEach-Object { if ($_.Ok) { $results[[string]$_.Path] = $_.Value } }
        }
        catch {
            Write-ScoutOperationalDetail -Level VERBOSE -Message "Operational parallel fetch unavailable: $($_.Exception.Message)"
        }
        Write-ScoutOperationalDetail -Level VERBOSE -Message ('Operational parallel fetch: {0} of {1} request(s) answered in {2} ms; the rest go through the sequential path.' -f $results.Count, $unique.Count, $timer.ElapsedMilliseconds)
        return $results
    }

    function Get-ScoutOperationalParallelRequest {
        <#
            The per-machine and per-NIC reads below (VM metrics and replication eligibility, Arc policy
            state, NIC effective rules and routes) used to run one at a time: on a 90-subscription tenant
            with 135 VMs, 352 Arc machines and 1,401 NICs that was about 3,600 requests in series, the
            NIC ones being asynchronous POSTs that ARM answers 202 and has to be polled. This fetches
            them 8 at a time first, GET or POST, following a 202 the way Invoke-ScoutOperationalArm
            does (poll the Location / Azure-AsyncOperation URL once a second, up to 30 times).

            Input: objects with Key, Path, Method ('GET'/'POST'), Payload (string or $null), PollAsync
            (bool) and NotFoundOk (bool). Output: a map Key -> @{ Kind = 'Ok' | 'NotFound'; Content =
            the raw response text }. The text is parsed on the caller's thread with
            ConvertFrom-ScoutTolerantJson, exactly as the sequential path parses it. Anything that did
            not answer cleanly (throttled past three tries, a 4xx, a timeout, an unfinished 202) is
            simply absent, and the caller sends it through Invoke-ScoutOperationalArm, which owns
            retries, warnings and health. No behaviour depends on this pass; it only removes waiting.
        #>
        param([AllowEmptyCollection()][object[]]$Requests)
        $results = @{}
        $work = @($Requests | Where-Object { $null -ne $_ -and -not [string]::IsNullOrWhiteSpace([string]$_.Path) })
        if ($work.Count -lt 2) { return $results }
        $restCommand = Get-Command Invoke-AzRestMethod -ErrorAction SilentlyContinue
        if ($null -eq $restCommand -or $restCommand.CommandType -ne 'Cmdlet') { return $results }
        try {
            $armUrl = 'https://management.azure.com/'
            $context = Get-AzContext -ErrorAction SilentlyContinue
            if ($null -ne $context -and $null -ne $context.PSObject.Properties['Environment'] -and $null -ne $context.Environment -and
                $null -ne $context.Environment.PSObject.Properties['ResourceManagerUrl'] -and
                -not [string]::IsNullOrWhiteSpace([string]$context.Environment.ResourceManagerUrl)) {
                $armUrl = [string]$context.Environment.ResourceManagerUrl
            }
            $tokenParams = @{ ResourceUrl = $armUrl; AsSecureString = $true; ErrorAction = 'Stop'; WarningAction = 'SilentlyContinue' }
            if ($null -ne $context -and $null -ne $context.PSObject.Properties['Tenant'] -and $null -ne $context.Tenant -and
                -not [string]::IsNullOrWhiteSpace([string]$context.Tenant.Id)) { $tokenParams['TenantId'] = [string]$context.Tenant.Id }
            $token = Get-AzAccessToken @tokenParams
            $authorization = 'Bearer ' + ($token.Token | ConvertFrom-SecureString -AsPlainText)
        }
        catch {
            Write-ScoutOperationalDetail -Level VERBOSE -Message "Operational parallel requests skipped, no ARM token: $($_.Exception.Message)"
            return $results
        }
        $baseUrl = $armUrl.TrimEnd('/')
        $shipped = @($work | ForEach-Object {
                [pscustomobject]@{
                    Key = [string]$_.Key; Path = [string]$_.Path; Method = [string]$_.Method
                    Payload = $_.Payload; PollAsync = [bool]$_.PollAsync; NotFoundOk = [bool]$_.NotFoundOk
                }
            })
        $timer = [System.Diagnostics.Stopwatch]::StartNew()
        try {
            $shipped | ForEach-Object -ThrottleLimit 8 -Parallel {
                $request = $_
                $headers = @{ Authorization = $using:authorization }
                $uri = if ($request.Path -match '^https?://') { $request.Path } else { $using:baseUrl + $request.Path }
                $outcome = $null
                for ($attempt = 1; $attempt -le 3 -and $null -eq $outcome; $attempt++) {
                    try {
                        $send = @{ Uri = $uri; Method = $request.Method; Headers = $headers; TimeoutSec = 120; SkipHttpErrorCheck = $true; ErrorAction = 'Stop' }
                        if ($request.Method -eq 'POST') {
                            $send['ContentType'] = 'application/json'
                            if ($null -ne $request.Payload) { $send['Body'] = [string]$request.Payload }
                        }
                        $response = Invoke-WebRequest @send
                        $status = [int]$response.StatusCode
                        if ($status -eq 202 -and $request.PollAsync) {
                            $location = $null
                            foreach ($name in 'Location', 'Azure-AsyncOperation') {
                                if ($response.Headers.ContainsKey($name)) { $location = [string]@($response.Headers[$name])[0]; break }
                            }
                            if ([string]::IsNullOrWhiteSpace($location)) { break }
                            for ($poll = 1; $poll -le 30; $poll++) {
                                Start-Sleep -Milliseconds 1000
                                $response = Invoke-WebRequest -Uri $location -Method GET -Headers $headers -TimeoutSec 120 -SkipHttpErrorCheck -ErrorAction Stop
                                $status = [int]$response.StatusCode
                                if ($status -ne 202) { break }
                            }
                        }
                        if ($status -ge 200 -and $status -lt 300 -and $status -ne 202) {
                            # A response without a text content type comes back as bytes; [string] on a
                            # byte[] would give "123 34 ...", so decode it.
                            $text = if ($response.Content -is [byte[]]) { [System.Text.Encoding]::UTF8.GetString($response.Content) } else { [string]$response.Content }
                            $outcome = [pscustomobject]@{ Key = $request.Key; Kind = 'Ok'; Content = $text }
                        }
                        elseif ($status -eq 404 -and $request.NotFoundOk) {
                            $outcome = [pscustomobject]@{ Key = $request.Key; Kind = 'NotFound'; Content = $null }
                        }
                        elseif ($status -eq 403) {
                            # A refused permission is a final answer: asking again one at a time would
                            # only be refused again. The caller records it (Register-ScoutOperationalDenied).
                            $text = if ($response.Content -is [byte[]]) { [System.Text.Encoding]::UTF8.GetString($response.Content) } else { [string]$response.Content }
                            $outcome = [pscustomobject]@{ Key = $request.Key; Kind = 'Denied'; Content = $text }
                        }
                        elseif ($status -in @(429, 500, 502, 503, 504) -and $attempt -lt 3) {
                            $wait = 1000 * $attempt
                            foreach ($name in 'Retry-After', 'x-ms-ratelimit-microsoft.costmanagement-entity-retry-after') {
                                if ($response.Headers.ContainsKey($name)) {
                                    $seconds = 0
                                    if ([int]::TryParse([string]@($response.Headers[$name])[0], [ref]$seconds)) { $wait = [Math]::Max($wait, [Math]::Min(60, $seconds) * 1000) }
                                }
                            }
                            Start-Sleep -Milliseconds $wait
                        }
                        else { break }
                    }
                    catch {
                        if ($attempt -ge 3 -or [string]$_.Exception.Message -notmatch '(?i)timed out|HttpClient\.Timeout|error occurred while sending|connection') { break }
                        Start-Sleep -Milliseconds (1000 * $attempt)
                    }
                }
                if ($null -ne $outcome) { $outcome }
            } | ForEach-Object {
                $results[[string]$_.Key] = $_
                if ($null -ne $RunProgressCommand) {
                    Update-ScoutRunProgressCount -Done $results.Count -Total $work.Count -Unit 'answered' -What 'fetching VM, Arc and NIC details 8 at a time'
                }
            }
        }
        catch {
            Write-ScoutOperationalDetail -Level VERBOSE -Message "Operational parallel requests unavailable: $($_.Exception.Message)"
        }
        Write-ScoutOperationalDetail -Level VERBOSE -Message ('Operational parallel requests: {0} of {1} answered 8-wide in {2} ms; the rest go through the sequential path.' -f $results.Count, $work.Count, $timer.ElapsedMilliseconds)
        return $results
    }

    function Use-ScoutOperationalPrefetch {
        <#
            Return the prefetched answer for Key as Invoke-ScoutOperationalArm would have returned it
            (parsed content, or the NotConfigured marker for an accepted 404), recording the request in
            the progress count and run log the same way. Without a prefetched answer, run Fallback --
            the ordinary sequential call.
        #>
        param(
            [Parameter(Mandatory)][hashtable]$Prefetch,
            [Parameter(Mandatory)][string]$Key,
            [Parameter(Mandatory)][string]$Dataset,
            [Parameter(Mandatory)][scriptblock]$Fallback,
            [AllowNull()][string]$ParentId,
            [switch]$Dynamic
        )
        if (-not $Prefetch.ContainsKey($Key)) { return & $Fallback }
        $answer = $Prefetch[$Key]
        $prefetchTimer = Start-ScoutOperationalRequest -Dataset $Dataset -Dynamic:$Dynamic
        if ($answer.Kind -eq 'Denied') {
            $deniedMessage = [string]$answer.Content
            try {
                $deniedBody = $deniedMessage | ConvertFrom-Json -ErrorAction Stop
                $deniedError = if ($deniedBody.PSObject.Properties['error']) { $deniedBody.error } else { $deniedBody }
                if ($deniedError.PSObject.Properties['message']) { $deniedMessage = 'AuthorizationFailed: ' + [string]$deniedError.message }
            }
            catch { $null = $_ }
            return Register-ScoutOperationalDenied -Dataset $Dataset -ParentId $ParentId -Message $deniedMessage -Timer $prefetchTimer
        }
        if ($answer.Kind -eq 'NotFound') {
            Complete-ScoutOperationalRequest -Dataset $Dataset -Timer $prefetchTimer -Status NotConfigured
            return [PSCustomObject]@{ __AZSCStatus = 'NotConfigured' }
        }
        $parsed = if ([string]::IsNullOrWhiteSpace([string]$answer.Content)) { $null } else { ConvertFrom-ScoutTolerantJson -Json ([string]$answer.Content) }
        Complete-ScoutOperationalRequest -Dataset $Dataset -Timer $prefetchTimer -Status Success
        return $parsed
    }

    # Built on the first patch-summary lookup; see ConvertTo-ScoutPatchAssessmentSummary.
    $PatchAssessmentIndex = @{ Map = $null }

    function ConvertTo-ScoutPatchAssessmentSummary {
        <#
            Shapes the Azure Update Manager `patchassessmentresources` row for one machine into the
            same property bag the previous `POST .../assessPatches` response produced, so the
            VMOperationalData / ArcServerOperationalData collectors need no change.

            Update Manager writes a `<machineId>/patchAssessmentResults/latest` row per assessed
            machine, whose properties carry `availablePatchCountByClassification` (a bag keyed by
            OS-vendor classification) rather than the flat `criticalAndSecurityPatchCount` /
            `otherPatchCount` the action response returned. Windows and Linux name those
            classifications differently, so both vocabularies are folded here:

              critical/security  Windows 'Critical' + 'Security'   Linux 'Security'
              other              everything else reported

            A machine Update Manager has not assessed inside its 7-day retention window has no row.
            That returns a NotAssessed status rather than a zero count -- "no data" and "no pending
            patches" are different findings and must not render identically.
        #>
        param(
            [Parameter(Mandatory)][string]$MachineId,
            [AllowEmptyCollection()][object[]]$Resources
        )

        # The lookup used to filter the WHOLE inventory once per machine (and, for a machine with no
        # row, to the end of it): 487 machines x a large inventory held a live run at one busy core
        # for many minutes with nothing logged. The rows are indexed once, by the machine id in front
        # of '/patchAssessmentResults/', keeping the first match exactly as Select-Object -First 1
        # did and comparing without regard to case as -like did.
        if ($null -eq $PatchAssessmentIndex.Map) {
            $PatchAssessmentIndex.Map = [System.Collections.Generic.Dictionary[string, object]]::new([System.StringComparer]::OrdinalIgnoreCase)
            foreach ($Candidate in @($Resources)) {
                $CandidateId = [string](Get-ScoutValue $Candidate @('id', 'ID'))
                $Marker = $CandidateId.IndexOf('/patchAssessmentResults/', [System.StringComparison]::OrdinalIgnoreCase)
                if ($Marker -lt 0) { continue }
                if ([string](Get-ScoutValue $Candidate @('type', 'TYPE')) -like '*/softwarepatches') { continue }
                $OwnerId = $CandidateId.Substring(0, $Marker)
                if (-not $PatchAssessmentIndex.Map.ContainsKey($OwnerId)) { $PatchAssessmentIndex.Map[$OwnerId] = $Candidate }
            }
        }
        $Row = @(if ($PatchAssessmentIndex.Map.ContainsKey($MachineId)) { $PatchAssessmentIndex.Map[$MachineId] })

        if ($Row.Count -eq 0) {
            return [PSCustomObject]@{ __AZSCStatus = 'NotAssessed' }
        }

        $Props = Get-ScoutValue $Row[0] @('properties', 'PROPERTIES')
        $ByClass = Get-ScoutValue $Props @('availablePatchCountByClassification')

        $Critical = 0
        $Other = 0
        if ($null -ne $ByClass) {
            foreach ($Entry in $ByClass.PSObject.Properties) {
                $Count = 0
                if (-not [int]::TryParse([string]$Entry.Value, [ref]$Count)) { continue }
                # Windows reports 'Critical'/'Security', Linux reports 'Security' -- match without
                # regard to case, since the vendor supplies these strings verbatim.
                if (@('critical', 'security') -contains $Entry.Name.ToLowerInvariant()) { $Critical += $Count }
                else { $Other += $Count }
            }
        }

        [PSCustomObject]@{
            criticalAndSecurityPatchCount = $Critical
            otherPatchCount               = $Other
            startDateTime                 = Get-ScoutValue $Props @('startDateTime')
            lastModifiedDateTime          = Get-ScoutValue $Props @('lastModifiedDateTime')
            rebootPending                 = Get-ScoutValue $Props @('rebootPending')
            patchServiceUsed              = Get-ScoutValue $Props @('patchServiceUsed')
            osType                        = Get-ScoutValue $Props @('osType')
        }
    }

    function ConvertTo-ScoutOperationalEnvelope {
        param(
            [Parameter(Mandatory)][string]$Type,
            [Parameter(Mandatory)]$Parent,
            [Parameter(Mandatory)][hashtable]$Properties
        )
        $Id = [string](Get-ScoutValue $Parent @('id', 'ID'))
        [PSCustomObject][ordered]@{
            type           = $Type
            id             = $Id
            subscriptionId = Get-ScoutValue $Parent @('subscriptionId', 'SubscriptionId')
            RESOURCEGROUP  = Get-ScoutValue $Parent @('resourceGroup', 'RESOURCEGROUP')
            name           = Get-ScoutValue $Parent @('name', 'NAME')
            properties     = [PSCustomObject]$Properties
        }
    }

    function ConvertTo-ScoutCostResultMap {
        param(
            [Parameter(Mandatory)][AllowEmptyCollection()][string[]]$ResourceIds,
            [Parameter(Mandatory)][AllowNull()]$Response
        )

        $result = @{}
        if ($null -ne (Get-ScoutValue $Response @('__AZSCError', '__AZSCStatus'))) {
            foreach ($resourceId in $ResourceIds) { $result[$resourceId.ToLowerInvariant()] = $Response }
            return $result
        }

        $properties = Get-ScoutValue $Response @('properties', 'Properties')
        $columns = @(Get-ScoutValue $properties @('columns', 'Columns'))
        $rows = @(Get-ScoutValue $properties @('rows', 'Rows'))
        $columnNames = @($columns | ForEach-Object { [string](Get-ScoutValue $_ @('name', 'Name')) })
        $resourceIdIndex = [Array]::FindIndex([string[]]$columnNames, [Predicate[string]]{ param($name) $name -ieq 'ResourceId' })
        $costIndex = [Array]::FindIndex([string[]]$columnNames, [Predicate[string]]{ param($name) $name -ieq 'PreTaxCost' })
        $currencyIndex = [Array]::FindIndex([string[]]$columnNames, [Predicate[string]]{ param($name) $name -ieq 'Currency' })

        if ($resourceIdIndex -lt 0 -or $costIndex -lt 0) {
            foreach ($resourceId in $ResourceIds) { $result[$resourceId.ToLowerInvariant()] = $Response }
            return $result
        }

        $costColumns = @($columns[$costIndex])
        if ($currencyIndex -ge 0) { $costColumns += $columns[$currencyIndex] }
        foreach ($rowValue in $rows) {
            $row = @($rowValue)
            if ($row.Count -le $resourceIdIndex) { continue }
            $resourceId = [string]$row[$resourceIdIndex]
            if ([string]::IsNullOrWhiteSpace($resourceId)) { continue }
            $costRow = @($row[$costIndex])
            if ($currencyIndex -ge 0 -and $row.Count -gt $currencyIndex) { $costRow += $row[$currencyIndex] }
            $result[$resourceId.ToLowerInvariant()] = [pscustomobject]@{
                id = Get-ScoutValue $Response @('id', 'Id')
                name = Get-ScoutValue $Response @('name', 'Name')
                type = Get-ScoutValue $Response @('type', 'Type')
                properties = [pscustomobject]@{
                    nextLink = $null
                    columns = $costColumns
                    rows = @(, $costRow)
                }
            }
        }

        foreach ($resourceId in $ResourceIds) {
            $key = $resourceId.ToLowerInvariant()
            if ($result.ContainsKey($key)) { continue }
            $result[$key] = [pscustomobject]@{
                properties = [pscustomobject]@{ nextLink = $null; columns = $costColumns; rows = @() }
            }
        }
        return $result
    }

    function Get-ScoutBatchedCostByResource {
        param(
            [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$InputResources,
            [Parameter(Mandatory)][string]$Dataset
        )

        $costById = @{}
        foreach ($subscriptionGroup in @($InputResources | Group-Object { [string](Get-ScoutValue $_ @('subscriptionId')) })) {
            $subscriptionId = [string]$subscriptionGroup.Name
            $groupRows = @($subscriptionGroup.Group)
            for ($offset = 0; $offset -lt $groupRows.Count; $offset += 100) {
                $batch = @($groupRows | Select-Object -Skip $offset -First 100)
                $resourceIds = @($batch | ForEach-Object { [string](Get-ScoutValue $_ @('id', 'ID')) } | Where-Object { $_ })
                if ($resourceIds.Count -eq 0 -or [string]::IsNullOrWhiteSpace($subscriptionId)) { continue }
                $payload = @{
                    type = 'Usage'
                    timeframe = 'MonthToDate'
                    dataset = @{
                        granularity = 'None'
                        filter = @{ dimensions = @{ name = 'ResourceId'; operator = 'In'; values = $resourceIds } }
                        aggregation = @{ totalCost = @{ name = 'PreTaxCost'; function = 'Sum' } }
                        grouping = @(@{ type = 'Dimension'; name = 'ResourceId' })
                    }
                } | ConvertTo-Json -Depth 10 -Compress
                $response = Invoke-ScoutOperationalArm -Dataset $Dataset `
                    -ParentId "/subscriptions/$subscriptionId" -Method POST `
                    -Path "/subscriptions/$subscriptionId/providers/Microsoft.CostManagement/query?api-version=2023-03-01" `
                    -Payload $payload -MaxAttempts 6
                $batchMap = ConvertTo-ScoutCostResultMap -ResourceIds $resourceIds -Response $response
                foreach ($key in $batchMap.Keys) { $costById[$key] = $batchMap[$key] }
            }
        }
        return $costById
    }

    # Vault discovery is subscription-scoped and protected-item discovery is vault-scoped. The
    # legacy row-loop repeated both requests for every VM in the same subscription, multiplying a
    # fixed result by the VM count. Cache the raw response at its real owning scope; every VM still
    # receives the same ReplicationProtectedItems payload it did before.
    $VaultsBySubscription = @{}
    $ProtectedItemsByVault = @{}
    # Use one common metrics window for the run. Each VM still has its own CPU and memory request;
    # combining those calls would couple their independent failure envelopes and change the schema.
    $MetricNow = (Get-Date).ToUniversalTime().ToString('o')
    $MetricStart = (Get-Date).AddDays(-7).ToUniversalTime().ToString('o')
    # One grouped Cost Management request per 100 machines/subscription replaces one throttled
    # request per machine. The response is split back into the exact per-resource cost row shape.
    $VmCostById = Get-ScoutBatchedCostByResource -InputResources $VirtualMachines -Dataset 'VirtualMachine.EstimatedCost'
    $ArcCostById = Get-ScoutBatchedCostByResource -InputResources $ArcMachines -Dataset 'ARCServers.EstimatedCost'

    # Fetch the independent per-machine and per-NIC reads 8 at a time up front (see
    # Get-ScoutOperationalParallelRequest). The loops below are unchanged except that each call first
    # looks for its prefetched answer; whatever is missing is read one at a time exactly as before.
    $OperationalPrefetchRequests = [System.Collections.Generic.List[object]]::new()
    foreach ($Vm in $VirtualMachines) {
        $Id = [string](Get-ScoutValue $Vm @('id', 'ID'))
        if ([string]::IsNullOrWhiteSpace($Id)) { continue }
        $BaseMetric = "$Id/providers/microsoft.insights/metrics?api-version=2019-07-01&timespan=$MetricStart/$MetricNow&interval=P1D&aggregation=Average"
        $SubscriptionId = [string](Get-ScoutValue $Vm @('subscriptionId'))
        $VmName = [string](Get-ScoutValue $Vm @('name', 'NAME'))
        $OperationalPrefetchRequests.Add([pscustomobject]@{ Key = "elig|$Id"; Path = "/subscriptions/$SubscriptionId/providers/Microsoft.RecoveryServices/replicationEligibilityResults/${VmName}?api-version=2022-10-01"; Method = 'GET'; Payload = $null; PollAsync = $false; NotFoundOk = $true })
        $OperationalPrefetchRequests.Add([pscustomobject]@{ Key = "cpu|$Id"; Path = "$BaseMetric&metricnames=Percentage+CPU"; Method = 'GET'; Payload = $null; PollAsync = $false; NotFoundOk = $true })
        $OperationalPrefetchRequests.Add([pscustomobject]@{ Key = "mem|$Id"; Path = "$BaseMetric&metricnames=Available+Memory+Bytes"; Method = 'GET'; Payload = $null; PollAsync = $false; NotFoundOk = $true })
    }
    foreach ($Arc in $ArcMachines) {
        $Id = [string](Get-ScoutValue $Arc @('id', 'ID'))
        if ([string]::IsNullOrWhiteSpace($Id)) { continue }
        $SubId = [string](Get-ScoutValue $Arc @('subscriptionId'))
        $OperationalPrefetchRequests.Add([pscustomobject]@{ Key = "arcpolicy|$Id"; Path = "/subscriptions/$SubId/providers/Microsoft.PolicyInsights/policyStates/latest/queryResults?api-version=2019-10-01&`$filter=resourceId eq '$Id'&`$top=100"; Method = 'POST'; Payload = '{}'; PollAsync = $false; NotFoundOk = $false })
    }
    foreach ($Nic in $NetworkInterfaces) {
        $Id = [string](Get-ScoutValue $Nic @('id', 'ID'))
        if ([string]::IsNullOrWhiteSpace($Id)) { continue }
        $nicProperties = Get-ScoutValue $Nic @('properties')
        if ($null -ne $nicProperties -and ((Get-ScoutValue $nicProperties @('privateEndpoint')) -or -not (Get-ScoutValue $nicProperties @('virtualMachine')))) { continue }
        $OperationalPrefetchRequests.Add([pscustomobject]@{ Key = "nsg|$Id"; Path = "$Id/effectiveNetworkSecurityGroups?api-version=2025-05-01"; Method = 'POST'; Payload = $null; PollAsync = $true; NotFoundOk = $false })
        $OperationalPrefetchRequests.Add([pscustomobject]@{ Key = "routes|$Id"; Path = "$Id/effectiveRouteTable?api-version=2025-05-01"; Method = 'POST'; Payload = $null; PollAsync = $true; NotFoundOk = $false })
    }
    $OperationalPrefetch = Get-ScoutOperationalParallelRequest -Requests $OperationalPrefetchRequests.ToArray()

    foreach ($Vm in $VirtualMachines) {
        $Id = [string](Get-ScoutValue $Vm @('id', 'ID'))
        if ([string]::IsNullOrWhiteSpace($Id)) { continue }
        $BaseMetric = "$Id/providers/microsoft.insights/metrics?api-version=2019-07-01&timespan=$MetricStart/$MetricNow&interval=P1D&aggregation=Average"
        # Keep the operational payloads at the collect boundary.  The two Compute report
        # collectors consume these envelopes later; they must never issue a per-row ARM call.
        $SubscriptionId = [string](Get-ScoutValue $Vm @('subscriptionId'))
        $VmName = [string](Get-ScoutValue $Vm @('name', 'NAME'))
        # 404 here means ASR has never evaluated this VM -- expected for most VMs, not a defect.
        $Eligibility = Use-ScoutOperationalPrefetch -Prefetch $OperationalPrefetch -ParentId $Id -Key "elig|$Id" -Dataset 'VirtualMachine.ReplicationEligibility' -Fallback {
            Invoke-ScoutOperationalArm -Dataset 'VirtualMachine.ReplicationEligibility' -ParentId $Id -QuietNotFound -Path "/subscriptions/$SubscriptionId/providers/Microsoft.RecoveryServices/replicationEligibilityResults/${VmName}?api-version=2022-10-01"
        }
        if (-not $VaultsBySubscription.ContainsKey($SubscriptionId)) {
            $VaultsBySubscription[$SubscriptionId] = Invoke-ScoutOperationalArm -Dataset 'VirtualMachine.ReplicationVaults' -ParentId $Id -Path "/subscriptions/$SubscriptionId/providers/Microsoft.RecoveryServices/vaults?api-version=2023-04-01"
        }
        $Vaults = $VaultsBySubscription[$SubscriptionId]
        $ProtectedItems = @()
        if ($null -eq (Get-ScoutValue $Vaults @('__AZSCError'))) {
            foreach ($Vault in @(Get-ScoutValue $Vaults @('value'))) {
                $VaultId = [string](Get-ScoutValue $Vault @('id'))
                $VaultName = [string](Get-ScoutValue $Vault @('name'))
                $VaultSegments = @($VaultId -split '/')
                $VaultResourceGroup = if ($VaultSegments.Count -gt 4) { $VaultSegments[4] } else { $null }
                if ([string]::IsNullOrWhiteSpace($VaultResourceGroup) -or [string]::IsNullOrWhiteSpace($VaultName)) { continue }
                $VaultCacheKey = if (-not [string]::IsNullOrWhiteSpace($VaultId)) {
                    $VaultId.ToLowerInvariant()
                }
                else {
                    ("$SubscriptionId/$VaultResourceGroup/$VaultName").ToLowerInvariant()
                }
                if (-not $ProtectedItemsByVault.ContainsKey($VaultCacheKey)) {
                    $ProtectedItemsByVault[$VaultCacheKey] = Invoke-ScoutOperationalArm -Dataset 'VirtualMachine.ReplicationProtectedItems' -ParentId $VaultId -Path "/subscriptions/$SubscriptionId/resourceGroups/$VaultResourceGroup/providers/Microsoft.RecoveryServices/vaults/$VaultName/replicationProtectedItems?api-version=2022-10-01" -DynamicRequest
                }
                $ProtectedItems += $ProtectedItemsByVault[$VaultCacheKey]
            }
        }
        $Properties = @{
            CpuMetrics = Use-ScoutOperationalPrefetch -Prefetch $OperationalPrefetch -ParentId $Id -Key "cpu|$Id" -Dataset 'VirtualMachine.CpuMetrics' -Fallback {
                Invoke-ScoutOperationalArm -Dataset 'VirtualMachine.CpuMetrics' -ParentId $Id -QuietNotFound -Path "$BaseMetric&metricnames=Percentage+CPU"
            }
            MemoryMetrics = Use-ScoutOperationalPrefetch -Prefetch $OperationalPrefetch -ParentId $Id -Key "mem|$Id" -Dataset 'VirtualMachine.MemoryMetrics' -Fallback {
                Invoke-ScoutOperationalArm -Dataset 'VirtualMachine.MemoryMetrics' -ParentId $Id -QuietNotFound -Path "$BaseMetric&metricnames=Available+Memory+Bytes"
            }
            ReplicationEligibility = $Eligibility
            ReplicationProtectedItems = $ProtectedItems
            EstimatedCost = if ($VmCostById.ContainsKey($Id.ToLowerInvariant())) { $VmCostById[$Id.ToLowerInvariant()] } else { [pscustomobject]@{ properties = [pscustomobject]@{ rows = @() } } }
        }
        ConvertTo-ScoutOperationalEnvelope -Type 'AZSC/Operational/VirtualMachine' -Parent $Vm -Properties $Properties
    }

    # Patch data is READ from the Azure Update Manager Resource Graph tables
    # (`patchassessmentresources` / `patchinstallationresources`) in Get-ScoutRawInventory, not
    # obtained by commanding each machine to scan itself. The previous implementation POSTed
    # `{vmId}/assessPatches` here -- an ARM *action*, not a read -- which triggered a fresh
    # guest-OS scan on every VM in the tenant on every run. See AB#6731.
    foreach ($Vm in $VirtualMachines) {
        $Id = [string](Get-ScoutValue $Vm @('id', 'ID'))
        if ([string]::IsNullOrWhiteSpace($Id)) { continue }
        $Patch = ConvertTo-ScoutPatchAssessmentSummary -MachineId $Id -Resources $Resources
        ConvertTo-ScoutOperationalEnvelope -Type 'AZSC/Operational/VMOperationalData' -Parent $Vm -Properties @{ PatchAssessment = $Patch }
    }

    foreach ($Arc in $ArcMachines) {
        $Id = [string](Get-ScoutValue $Arc @('id', 'ID'))
        if ([string]::IsNullOrWhiteSpace($Id)) { continue }
        $Patch = ConvertTo-ScoutPatchAssessmentSummary -MachineId $Id -Resources $Resources
        ConvertTo-ScoutOperationalEnvelope -Type 'AZSC/Operational/ArcServerOperationalData' -Parent $Arc -Properties @{ PatchAssessment = $Patch }

        $SubId = [string](Get-ScoutValue $Arc @('subscriptionId'))
        $Policy = Use-ScoutOperationalPrefetch -Prefetch $OperationalPrefetch -ParentId $Id -Key "arcpolicy|$Id" -Dataset 'ARCServers.PolicyCompliance' -Fallback {
            Invoke-ScoutOperationalArm -Dataset 'ARCServers.PolicyCompliance' -ParentId $Id -Method POST -Path "/subscriptions/$SubId/providers/Microsoft.PolicyInsights/policyStates/latest/queryResults?api-version=2019-10-01&`$filter=resourceId eq '$Id'&`$top=100" -Payload '{}'
        }
        # Arc-enabled servers (Microsoft.HybridCompute/machines) do not publish guest-OS metrics
        # through the ARM Insights metrics API at all -- that endpoint only ever exposes host-level
        # platform metrics, and Arc has no Azure-managed host layer. Guest CPU/memory for Arc is only
        # available via Azure Monitor Agent -> Log Analytics (VM Insights Perf table), a different
        # data source. Calling microsoft.insights/metrics here 400s for every machine, always -- do
        # not call it. See ADO Bug 6733.
        $Cpu = [PSCustomObject]@{ __AZSCStatus = 'NotSupportedForArc' }
        $Cost = if ($ArcCostById.ContainsKey($Id.ToLowerInvariant())) { $ArcCostById[$Id.ToLowerInvariant()] } else { [pscustomobject]@{ properties = [pscustomobject]@{ rows = @() } } }
        ConvertTo-ScoutOperationalEnvelope -Type 'AZSC/Operational/ARCServers' -Parent $Arc -Properties @{ PolicyCompliance = $Policy; CpuMetrics = $Cpu; EstimatedCost = $Cost }
    }

    # AB#7367: configured route tables and NSG rules do not describe the state Azure actually
    # applies to a NIC after subnet associations, platform routes, BGP, peering, and multiple NSG
    # scopes are combined. These read-only POST actions return that effective control-plane state.
    # Every NIC receives an envelope even when either request is denied or unsupported, so the
    # discovery index can distinguish an unavailable detail from an absent NIC.
    foreach ($Nic in $NetworkInterfaces) {
        $Id = [string](Get-ScoutValue $Nic @('id', 'ID'))
        if ([string]::IsNullOrWhiteSpace($Id)) { continue }
        $nicProperties = Get-ScoutValue $Nic @('properties')
        $attachedVm = Get-ScoutValue $nicProperties @('virtualMachine')
        $privateEndpoint = Get-ScoutValue $nicProperties @('privateEndpoint')
        # A minimal/unknown resource shape is not proof of non-applicability. Only skip
        # when ARM supplied properties establishing that this NIC is not attached to a VM.
        if ($null -ne $nicProperties -and ($privateEndpoint -or -not $attachedVm)) {
            $reason = 'Not applicable: effective NIC rules and routes require a network interface attached to a running virtual machine.'
            foreach ($dataset in @('NetworkInterface.EffectiveNetworkSecurityGroups', 'NetworkInterface.EffectiveRouteTable')) {
                $timer = Start-ScoutOperationalRequest -Dataset $dataset
                Add-ScoutOperationalHealth -Dataset $dataset -Reason $reason -ParentId $Id -Status NotAssessed
                Complete-ScoutOperationalRequest -Dataset $dataset -Timer $timer -Status NotSupported -Attempts 0
            }
            $notApplicable = [pscustomobject]@{ __AZSCStatus = 'NotApplicable'; Reason = $reason }
            ConvertTo-ScoutOperationalEnvelope -Type 'AZSC/Operational/NetworkInterface' -Parent $Nic -Properties @{
                EffectiveNetworkSecurityGroups = $notApplicable
                EffectiveRouteTable = $notApplicable
            }
            continue
        }
        $effectiveNsgs = Use-ScoutOperationalPrefetch -Prefetch $OperationalPrefetch -ParentId $Id -Key "nsg|$Id" -Dataset 'NetworkInterface.EffectiveNetworkSecurityGroups' -Fallback {
            Invoke-ScoutOperationalArm `
                -Dataset 'NetworkInterface.EffectiveNetworkSecurityGroups' `
                -ParentId $Id `
                -Method POST `
                -PollAsync `
                -Path "$Id/effectiveNetworkSecurityGroups?api-version=2025-05-01"
        }
        $effectiveRoutes = Use-ScoutOperationalPrefetch -Prefetch $OperationalPrefetch -ParentId $Id -Key "routes|$Id" -Dataset 'NetworkInterface.EffectiveRouteTable' -Fallback {
            Invoke-ScoutOperationalArm `
                -Dataset 'NetworkInterface.EffectiveRouteTable' `
                -ParentId $Id `
                -Method POST `
                -PollAsync `
                -Path "$Id/effectiveRouteTable?api-version=2025-05-01"
        }
        ConvertTo-ScoutOperationalEnvelope -Type 'AZSC/Operational/NetworkInterface' -Parent $Nic -Properties @{
            EffectiveNetworkSecurityGroups = $effectiveNsgs
            EffectiveRouteTable            = $effectiveRoutes
        }
    }

    $SubscriptionsById = @{}
    foreach ($Subscription in @($Subscriptions)) {
        $SubscriptionKey = [string](Get-ScoutValue $Subscription @('id', 'Id'))
        if (-not [string]::IsNullOrWhiteSpace($SubscriptionKey) -and -not $SubscriptionsById.ContainsKey($SubscriptionKey)) {
            $SubscriptionsById[$SubscriptionKey] = $Subscription
        }
    }
    $StorageContext = Get-AzContext -ErrorAction SilentlyContinue
    $StorageIndexesBySubscription = @{}
    $StorageSubscriptionOrder = [System.Collections.Generic.List[string]]::new()
    for ($StorageIndex = 0; $StorageIndex -lt $StorageAccounts.Count; $StorageIndex++) {
        $StorageSubscriptionId = [string](Get-ScoutValue $StorageAccounts[$StorageIndex] @('subscriptionId', 'SubscriptionId'))
        if (-not $StorageIndexesBySubscription.ContainsKey($StorageSubscriptionId)) {
            $StorageIndexesBySubscription[$StorageSubscriptionId] = [System.Collections.Generic.List[int]]::new()
            $StorageSubscriptionOrder.Add($StorageSubscriptionId)
        }
        $StorageIndexesBySubscription[$StorageSubscriptionId].Add($StorageIndex)
    }
    $StorageResults = [object[]]::new($StorageAccounts.Count)
    try {
        # Enter each subscription once, collect every account in that scope, then move on. Results
        # are stored by original index and emitted afterward so grouping remote work does not change
        # the public envelope order.
        foreach ($SubscriptionId in $StorageSubscriptionOrder) {
            $StorageContextError = $null
            try {
                if ([string]::IsNullOrWhiteSpace($SubscriptionId)) { throw 'Storage account has no subscriptionId.' }
                $contextParams = @{ Subscription = $SubscriptionId; ErrorAction = 'Stop' }
                $tenantId = if ($SubscriptionsById.ContainsKey($SubscriptionId)) {
                    Get-ScoutValue $SubscriptionsById[$SubscriptionId] @('tenantId', 'TenantId')
                }
                else { $null }
                if (-not $tenantId -and $StorageContext -and $StorageContext.Tenant) { $tenantId = $StorageContext.Tenant.Id }
                if ($tenantId) { $contextParams['Tenant'] = $tenantId }
                Invoke-ScoutOperationalTrackedCommand -Dataset 'StorageAccounts.EnterSubscriptionContext' -Operation {
                    Set-AzContext @contextParams | Out-Null
                } | Out-Null
            }
            catch {
                $StorageContextError = $_.Exception.Message
            }

            foreach ($AccountIndex in $StorageIndexesBySubscription[$SubscriptionId]) {
                $Account = $StorageAccounts[$AccountIndex]
                $Id = [string](Get-ScoutValue $Account @('id', 'ID'))
                if ($StorageContextError) {
                    Write-Warning "Get-ScoutOperationalCollectorEnrichment: StorageAccounts.BlobService failed for '$Id': $StorageContextError"
                    $Blob = [PSCustomObject]@{ __AZSCError = $StorageContextError }
                    $FileError = "Subscription context was not entered: $StorageContextError"
                    Write-Warning "Get-ScoutOperationalCollectorEnrichment: StorageAccounts.FileService failed for '$Id': $FileError"
                    $File = [PSCustomObject]@{ __AZSCError = $FileError }
                }
                else {
                    # A FileStorage account has no blob service. Azure answers the lookup with
                    # 400 FeatureNotSupportedForAccount, which the cmdlet reports only as "invalid
                    # status code 'BadRequest'", so the account kind is the reliable signal.
                    $AccountKind = [string](Get-ScoutValue $Account @('kind', 'Kind', 'KIND'))
                    if ($AccountKind -eq 'FileStorage') {
                        Write-Verbose "Get-ScoutOperationalCollectorEnrichment: StorageAccounts.BlobService is not supported for FileStorage account '$Id'."
                        $Blob = [PSCustomObject]@{ __AZSCStatus = 'NotSupported' }
                    }
                    else {
                        try {
                            $Blob = Invoke-ScoutOperationalTrackedCommand -Dataset 'StorageAccounts.BlobService' -Operation {
                                Get-AzStorageBlobServiceProperty -ResourceGroupName (Get-ScoutValue $Account @('resourceGroup', 'RESOURCEGROUP')) -Name (Get-ScoutValue $Account @('name', 'NAME')) -ErrorAction Stop
                            } -QuietUnsupportedPattern '(?i)Blob is not supported for the account'
                        }
                        catch {
                            if ($_.Exception.Message -match '(?i)Blob is not supported for the account') {
                                Write-Verbose "Get-ScoutOperationalCollectorEnrichment: StorageAccounts.BlobService is not supported for '$Id'."
                                $Blob = [PSCustomObject]@{ __AZSCStatus = 'NotSupported' }
                            }
                            else {
                                Write-Warning "Get-ScoutOperationalCollectorEnrichment: StorageAccounts.BlobService failed for '$Id': $($_.Exception.Message)"
                                $Blob = [PSCustomObject]@{ __AZSCError = $_.Exception.Message }
                            }
                        }
                    }
                    # The mirror image for files: blob-only account kinds, and a Premium general-purpose
                    # account (page blobs only, SKU tier Premium), have no file service and answer
                    # "File is not supported for the account" (seen live on three accounts, each also an
                    # ERROR line in the run log). They are not asked (#110).
                    $AccountSku = Get-ScoutValue $Account @('sku', 'SKU')
                    $AccountSkuName = if ($AccountSku -is [System.Collections.IDictionary]) { [string]$AccountSku['name'] } else { [string](Get-ScoutValue $AccountSku @('name', 'Name')) }
                    $AccountSkuTier = if ($AccountSku -is [System.Collections.IDictionary]) { [string]$AccountSku['tier'] } else { [string](Get-ScoutValue $AccountSku @('tier', 'Tier')) }
                    $HasNoFileService = $AccountKind -in @('BlobStorage', 'BlockBlobStorage') -or
                        ($AccountKind -in @('Storage', 'StorageV2') -and ($AccountSkuTier -ieq 'Premium' -or $AccountSkuName -like 'Premium_*'))
                    if ($HasNoFileService) {
                        Write-Verbose "Get-ScoutOperationalCollectorEnrichment: StorageAccounts.FileService is not supported for '$Id' (kind $AccountKind, SKU $AccountSkuName)."
                        $File = [PSCustomObject]@{ __AZSCStatus = 'NotSupported' }
                    }
                    else { try {
                        $File = Invoke-ScoutOperationalTrackedCommand -Dataset 'StorageAccounts.FileService' -Operation {
                            Get-AzStorageFileServiceProperty -ResourceGroupName (Get-ScoutValue $Account @('resourceGroup', 'RESOURCEGROUP')) -Name (Get-ScoutValue $Account @('name', 'NAME')) -ErrorAction Stop
                        } -QuietUnsupportedPattern '(?i)File is not supported for the account'
                    }
                    catch {
                        if ($_.Exception.Message -match '(?i)File is not supported for the account') {
                            Write-Verbose "Get-ScoutOperationalCollectorEnrichment: StorageAccounts.FileService is not supported for '$Id'."
                            $File = [PSCustomObject]@{ __AZSCStatus = 'NotSupported' }
                        }
                        else {
                            Write-Warning "Get-ScoutOperationalCollectorEnrichment: StorageAccounts.FileService failed for '$Id': $($_.Exception.Message)"
                            $File = [PSCustomObject]@{ __AZSCError = $_.Exception.Message }
                        }
                    } }
                }
                $StorageResults[$AccountIndex] = [PSCustomObject]@{ BlobService = $Blob; FileService = $File }
            }
        }
    }
    finally {
        if ($StorageContext -and $StorageContext.Subscription -and $StorageContext.Subscription.Id) {
            $restoreParams = @{ Subscription = $StorageContext.Subscription.Id; ErrorAction = 'SilentlyContinue' }
            if ($StorageContext.Tenant -and $StorageContext.Tenant.Id) { $restoreParams['Tenant'] = $StorageContext.Tenant.Id }
            try {
                Invoke-ScoutOperationalTrackedCommand -Dataset 'StorageAccounts.RestoreSubscriptionContext' -Operation {
                    Set-AzContext @restoreParams | Out-Null
                } | Out-Null
            }
            catch {
                Write-Warning "Get-ScoutOperationalCollectorEnrichment: restoring the original subscription context failed: $($_.Exception.Message)"
            }
        }
    }
    for ($StorageIndex = 0; $StorageIndex -lt $StorageAccounts.Count; $StorageIndex++) {
        $Account = $StorageAccounts[$StorageIndex]
        $Result = $StorageResults[$StorageIndex]
        ConvertTo-ScoutOperationalEnvelope -Type 'AZSC/Operational/StorageAccount' -Parent $Account -Properties @{
            BlobService = $Result.BlobService
            FileService = $Result.FileService
        }
    }

    if ($IncludeProviderResourceDetails) {
        # AB#7366: ARG is the universal discovery pass, but its `properties` bag is not guaranteed
        # to equal the resource provider's GET response. Resolve API versions once per provider
        # namespace and then GET every concrete ARM resource. Failures become resource-scoped
        # health records; the ARG parent remains in the inventory and is marked Partial.
        $armResources = @(Get-ScoutUniqueResource -InputRows @($Resources | Where-Object {
                $candidateType = [string](Get-ScoutValue $_ @('type', 'TYPE'))
                $candidateId = [string](Get-ScoutValue $_ @('id', 'ID'))
                # Rows from the other Resource Graph tables (role and policy assignments, Lighthouse,
                # extension and connector resources, ...) are already complete and many have no
                # per-resource GET at the subscription scope (live 3.18.6: 114 failed reads, a
                # Partial run). Their Resource Graph row is the record.
                $fromDiscoveryTable = $_.PSObject.Properties['AZSCSourceTable'] -and -not [string]::IsNullOrWhiteSpace([string]$_.AZSCSourceTable)
                -not $fromDiscoveryTable -and $candidateType -match '(?i)^microsoft\.[^/]+/.+' -and $candidateId -match '(?i)/providers/'
            }))
        # Pass 1 plans every request; pass 2 fetches the per-resource details concurrently; pass 3
        # records them exactly as before. A 42-subscription tenant spent 6 m 48 s here making 919
        # requests strictly one after another: 118 provider-metadata reads (the same namespace
        # re-read for every subscription) and 596 per-resource GETs.
        #
        # Provider API versions are a property of the provider, not of the subscription, so the
        # metadata is cached per namespace. A failed read is not cached: the next subscription
        # that has the namespace tries again, so one subscription's denial cannot blank the rest.
        $providerMetadataByNamespace = @{}
        $plan = [System.Collections.Generic.List[object]]::new()
        foreach ($resource in $armResources) {
            $id = [string](Get-ScoutValue $resource @('id', 'ID'))
            $resourceType = [string](Get-ScoutValue $resource @('type', 'TYPE'))
            $subscriptionId = [string](Get-ScoutValue $resource @('subscriptionId', 'SubscriptionId'))
            if ([string]::IsNullOrWhiteSpace($id) -or [string]::IsNullOrWhiteSpace($subscriptionId)) { continue }
            $typeParts = @($resourceType -split '/', 2)
            if ($typeParts.Count -ne 2) { continue }
            $namespace = $typeParts[0]
            $providerType = $typeParts[1]
            $providerKey = $namespace.ToLowerInvariant()
            $cachedMetadata = if ($providerMetadataByNamespace.ContainsKey($providerKey)) { $providerMetadataByNamespace[$providerKey] } else { $null }
            if ($null -eq $cachedMetadata -or -not [string]::IsNullOrWhiteSpace([string](Get-ScoutValue $cachedMetadata @('__AZSCError')))) {
                if ($null -eq $cachedMetadata -or -not $providerMetadataByNamespace.ContainsKey("$providerKey|$subscriptionId")) {
                    $fetchedMetadata = Invoke-ScoutOperationalArm `
                        -Dataset "ProviderDetails.Metadata.$namespace" `
                        -ParentId "/subscriptions/$subscriptionId/providers/$namespace" `
                        -Path "/subscriptions/$subscriptionId/providers/${namespace}?api-version=2021-04-01" `
                        -DynamicRequest
                    $providerMetadataByNamespace["$providerKey|$subscriptionId"] = $true
                    if ($null -eq $cachedMetadata -or [string]::IsNullOrWhiteSpace([string](Get-ScoutValue $fetchedMetadata @('__AZSCError')))) {
                        $providerMetadataByNamespace[$providerKey] = $fetchedMetadata
                    }
                }
            }
            $plan.Add([pscustomobject]@{
                    Resource = $resource; Id = $id; ResourceType = $resourceType; Namespace = $namespace
                    ProviderType = $providerType; Metadata = $providerMetadataByNamespace[$providerKey]
                })
        }

        foreach ($item in $plan) {
            # The final per-namespace entry: a later subscription may have succeeded where the
            # first one this resource saw was denied.
            $item.Metadata = $providerMetadataByNamespace[$item.Namespace.ToLowerInvariant()]
            $apiVersion = @()
            $metadataError = [string](Get-ScoutValue $item.Metadata @('__AZSCError'))
            if ([string]::IsNullOrWhiteSpace($metadataError)) {
                $typeMetadata = @(Get-ScoutValue $item.Metadata @('resourceTypes', 'ResourceTypes') | Where-Object {
                        [string](Get-ScoutValue $_ @('resourceType', 'ResourceTypeName')) -ieq $item.ProviderType
                    } | Select-Object -First 1)
                $apiVersions = if ($typeMetadata.Count -gt 0) { @((Get-ScoutValue $typeMetadata[0] @('apiVersions', 'ApiVersions')) | Where-Object { $_ }) } else { @() }
                $stableVersions = @($apiVersions | Where-Object { [string]$_ -notmatch '(?i)preview|beta|alpha|private' })
                $candidateVersions = if ($stableVersions.Count -gt 0) { $stableVersions } else { $apiVersions }
                $apiVersion = @($candidateVersions | Sort-Object -Descending | Select-Object -First 1)
                $item | Add-Member -NotePropertyName TypeListed -NotePropertyValue ($typeMetadata.Count -gt 0)
            }
            else { $item | Add-Member -NotePropertyName TypeListed -NotePropertyValue $false }
            $item | Add-Member -NotePropertyName MetadataError -NotePropertyValue $metadataError
            $item | Add-Member -NotePropertyName ApiVersion -NotePropertyValue $(if ($apiVersion.Count -gt 0) { [string]$apiVersion[0] } else { '' })
            $item | Add-Member -NotePropertyName Path -NotePropertyValue $(if ($apiVersion.Count -gt 0 -and -not [string]::IsNullOrWhiteSpace([string]$apiVersion[0])) { "$($item.Id)?api-version=$($apiVersion[0])" } else { '' })
        }

        $prefetchedDetails = Get-ScoutOperationalParallelGet -Paths @($plan | Where-Object { $_.Path } | ForEach-Object { $_.Path })

        foreach ($item in $plan) {
            $resource = $item.Resource; $id = $item.Id; $resourceType = $item.ResourceType
            $namespace = $item.Namespace; $providerType = $item.ProviderType
            $metadataError = $item.MetadataError
            if (-not [string]::IsNullOrWhiteSpace($metadataError)) {
                Add-ScoutOperationalHealth -Dataset 'ProviderDetails.Resource' -Reason "Provider API-version discovery failed: $metadataError" `
                    -ParentId $id -ResourceType $resourceType -Collector 'Discovery/ProviderDetails'
                continue
            }
            if ([string]::IsNullOrWhiteSpace($item.ApiVersion)) {
                if (-not $item.TypeListed) {
                    # The provider answered and does not list this type at all. Such rows exist
                    # only in Resource Graph (patch assessment and installation results are the
                    # common case: 133 of them in one field run), so there is no per-resource GET
                    # to make and nothing is missing. Recording them as Unavailable marked the
                    # whole discovery Partial for data Azure never offers.
                    Add-ScoutOperationalHealth -Dataset 'ProviderDetails.Resource' -Status NotAssessed `
                        -Reason "Not applicable: Azure does not publish a per-resource detail API for '$resourceType'; the Resource Graph row is the complete record." `
                        -ParentId $id -ResourceType $resourceType -Collector 'Discovery/ProviderDetails'
                    continue
                }
                Add-ScoutOperationalHealth -Dataset 'ProviderDetails.Resource' -Reason "No API version was advertised for provider type '$providerType'." `
                    -ParentId $id -ResourceType $resourceType -Collector 'Discovery/ProviderDetails'
                continue
            }
            $detailDataset = "ProviderDetails.Resource.$namespace.$providerType"
            if ($prefetchedDetails.ContainsKey($item.Path)) {
                # Fetched in the concurrent pass. Record it like any other request so the progress
                # count and the run log still show one line per resource.
                $prefetchTimer = Start-ScoutOperationalRequest -Dataset $detailDataset -Dynamic
                $detail = $prefetchedDetails[$item.Path]
                Complete-ScoutOperationalRequest -Dataset $detailDataset -Timer $prefetchTimer -Status Success
            }
            else {
                # Not fetched, or the concurrent attempt failed: the ordinary path, with its
                # retries, warning and health record.
                $detail = Invoke-ScoutOperationalArm `
                    -Dataset $detailDataset `
                    -ParentId $id `
                    -Path $item.Path `
                    -DynamicRequest
            }
            $detailError = [string](Get-ScoutValue $detail @('__AZSCError'))
            if (-not [string]::IsNullOrWhiteSpace($detailError)) {
                Add-ScoutOperationalHealth -Dataset 'ProviderDetails.Resource' -Reason $detailError `
                    -ParentId $id -ResourceType $resourceType -Collector 'Discovery/ProviderDetails'
            }
            elseif ([string](Get-ScoutValue $detail @('__AZSCStatus')) -eq 'ParentDeleted') {
                # Deleted between discovery and this read (#110): not assessed, not a failure. Recorded
                # here because only this loop knows the resource type and collector to attribute it to.
                Add-ScoutOperationalHealth -Dataset 'ProviderDetails.Resource' -Status NotAssessed `
                    -Reason ([string](Get-ScoutValue $detail @('Reason'))) `
                    -ParentId $id -ResourceType $resourceType -Collector 'Discovery/ProviderDetails'
            }
            ConvertTo-ScoutOperationalEnvelope -Type 'AZSC/ProviderDetail' -Parent $resource -Properties @{
                ApiVersion = [string]$item.ApiVersion
                Payload    = $detail
            }
        }
    }

    $ResourceCounts = @{}
    $ResourceGroupCounts = @{}
    foreach ($Resource in @($Resources)) {
        $SubId = [string](Get-ScoutValue $Resource @('subscriptionId'))
        if ([string]::IsNullOrWhiteSpace($SubId)) { continue }
        $ResourceCounts[$SubId] = 1 + [int]($ResourceCounts[$SubId])
        if ((Get-ScoutValue $Resource @('type', 'TYPE')) -ieq 'microsoft.resources/subscriptions/resourcegroups') {
            $ResourceGroupCounts[$SubId] = 1 + [int]($ResourceGroupCounts[$SubId])
        }
    }
    $ManagementGroups = @{}
    try {
        # AB#6779 -- `@(Search-AzGraph ...)` yields the PSResourceGraphResponse WRAPPER, not the rows.
        # Reading `.Data` is the shape that behaves the same whether the result is empty or not.
        $GraphResponse = Invoke-ScoutOperationalTrackedCommand -Dataset 'AllSubscriptions.ManagementGroupPath' -Operation {
            Search-AzGraph -Query "resourcecontainers | where type == 'microsoft.resources/subscriptions' | extend mgChain = properties.managementGroupAncestorsChain | project subscriptionId, mgChain" -First 1000 -ErrorAction Stop
        }
        # Assigned in statements: `$x = if (...) { @() }` yields $null, because an empty array
        # contributes nothing to the output stream an if-block returns through. Harmless for the
        # `foreach` just below, which tolerates $null -- but the same idiom DOES throw where the
        # result's `.Count` is read, so all four Search-AzGraph sites are written the one way.
        $GraphRows = @()
        if ($null -ne $GraphResponse -and $GraphResponse.PSObject.Properties['Data']) {
            $GraphRows = @($GraphResponse.Data)
        }
        elseif ($null -ne $GraphResponse) {
            $GraphRows = @($GraphResponse)
        }
        foreach ($GraphRow in $GraphRows) {
            $Chain = @(Get-ScoutValue $GraphRow @('mgChain'))
            [array]::Reverse($Chain)
            $ManagementGroups[[string](Get-ScoutValue $GraphRow @('subscriptionId'))] = if ($Chain.Count -gt 0) { ($Chain | ForEach-Object { Get-ScoutValue $_ @('displayName') }) -join ' / ' } else { 'Tenant Root' }
        }
    }
    catch {
        Write-Warning "Get-ScoutOperationalCollectorEnrichment: AllSubscriptions.ManagementGroupPath failed: $($_.Exception.Message)"
    }
    foreach ($Subscription in @($Subscriptions)) {
        $SubId = [string](Get-ScoutValue $Subscription @('id', 'Id'))
        if ([string]::IsNullOrWhiteSpace($SubId)) { continue }
        [PSCustomObject][ordered]@{
            type = 'AZSC/Management/SubscriptionEnrichment'; id = $SubId; subscriptionId = $SubId
            name = Get-ScoutValue $Subscription @('name', 'Name')
            properties = [PSCustomObject]@{
                ResourceCount = [int]$ResourceCounts[$SubId]
                ResourceGroupCount = [int]$ResourceGroupCounts[$SubId]
                ManagementGroupPath = if ($ManagementGroups.ContainsKey($SubId)) { $ManagementGroups[$SubId] } else { 'Unknown' }
                Subscription = $Subscription
            }
        }
    }

    $ProgressState.Started.Stop()
    $progressStatus = 'Operational enrichment complete: {0} requests; {1} unavailable' -f
        $ProgressState.Completed, $ProgressState.Failed
    if (Get-Command Write-ScoutProgress -ErrorAction SilentlyContinue) {
        Write-ScoutProgress -Id 3 -ParentId 2 -Activity 'Operational enrichment' `
            -Status $progressStatus -Completed
    }
    else {
        Write-Progress -Id 3 -ParentId 2 -Activity 'Operational enrichment' `
            -Status $progressStatus -Completed
    }
    $completionStatus = if ($ProgressState.Failed -gt 0) { 'Partial' } else { 'Completed' }
    Write-ScoutOperationalDetail -Level VERBOSE -Message (
        'Operational enrichment complete: status={0}; completed={1}; planned={2}; unavailable={3}; elapsed={4}' -f
            $completionStatus,
            $ProgressState.Completed, $ProgressState.Planned, $ProgressState.Failed,
            $ProgressState.Started.Elapsed.ToString('dd\:hh\:mm\:ss\.fff')
    )
}
