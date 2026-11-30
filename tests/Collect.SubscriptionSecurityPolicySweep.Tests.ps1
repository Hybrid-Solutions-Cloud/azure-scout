#Requires -Version 7.0
#Requires -Modules Pester

<#
    Focused, offline tests for the AB#5638 subscription security/policy collect phase.
    Every Azure command is stubbed; these tests never require credentials or network access.
#>

BeforeAll {
    $script:root = Split-Path $PSScriptRoot -Parent
    . "$script:root/src/collect/Get-ScoutSubscriptionSecurityPolicySweep.ps1"

    $script:subscriptions = @(
        [pscustomobject]@{ id = 'sub-1'; name = 'First subscription' }
        [pscustomobject]@{ id = 'sub-2'; name = 'Second subscription' }
    )

    function Initialize-ScoutSweepStub {
        $script:currentSubscription = 'original-sub'
        $script:contextCalls = [System.Collections.Generic.List[string]]::new()
        $script:assessmentAttempts = @{}
        $script:sleepCalls = [System.Collections.Generic.List[int]]::new()
        $script:failPolicySubscription = $null
        $script:retryAssessmentSubscription = $null
        $script:unregisteredPricingSubscription = $null
        $script:pricingErrorActions = [System.Collections.Generic.List[string]]::new()
        $script:failContextSubscription = $null
        $script:deniedDataset = $null

        function global:Get-AzContext {
            param($ErrorAction)
            $null = $ErrorAction
            [pscustomobject]@{
                Subscription = [pscustomobject]@{ Id = 'original-sub' }
            }
        }

        function global:Set-AzContext {
            param($SubscriptionId, $ErrorAction)
            $null = $ErrorAction
            if ($SubscriptionId -eq $script:failContextSubscription) {
                throw "Cannot enter $SubscriptionId"
            }
            $script:currentSubscription = $SubscriptionId
            $script:contextCalls.Add($SubscriptionId)
        }

        function global:Get-AzSecurityAlert {
            param($ErrorAction)
            $null = $ErrorAction
            if ($script:deniedDataset -eq 'DefenderAlerts') { throw 'HTTP 403 AuthorizationFailed: alerts/read denied' }
            [pscustomobject]@{ Name = "alert-$script:currentSubscription" }
        }

        function global:Get-AzSecurityAssessment {
            param($ErrorAction, $ErrorVariable)
            $null = $ErrorAction, $ErrorVariable
            if ($script:deniedDataset -eq 'DefenderAssessments') { throw 'HTTP 403 AuthorizationFailed: assessments/read denied' }
            $subId = $script:currentSubscription
            if (-not $script:assessmentAttempts.ContainsKey($subId)) {
                $script:assessmentAttempts[$subId] = 0
            }
            $script:assessmentAttempts[$subId]++
            if (
                $subId -eq $script:retryAssessmentSubscription -and
                $script:assessmentAttempts[$subId] -lt 3
            ) {
                throw 'HTTP 500 InternalServerError'
            }
            [pscustomobject]@{ Name = "assessment-$subId" }
        }

        function global:Get-AzSecurityPricing {
            param($ErrorAction, $ErrorVariable)
            $null = $ErrorVariable
            $script:pricingErrorActions.Add([string]$ErrorAction)
            if ($script:deniedDataset -eq 'DefenderPricing') { throw 'HTTP 403 AuthorizationFailed: pricings/read denied' }
            if ($script:currentSubscription -eq $script:unregisteredPricingSubscription) {
                throw "Subscription is not registered to use namespace 'Microsoft.Security'"
            }
            [pscustomobject]@{ Name = "pricing-$script:currentSubscription" }
        }

        function global:Get-AzSecuritySecureScore {
            param($ErrorAction)
            $null = $ErrorAction
            if ($script:deniedDataset -eq 'DefenderSecureScores') { throw 'HTTP 403 AuthorizationFailed: secureScores/read denied' }
            [pscustomobject]@{ Name = "score-$script:currentSubscription" }
        }

        function global:Get-AzSecuritySecureScoreControl {
            param($ErrorAction)
            $null = $ErrorAction
            if ($script:deniedDataset -eq 'DefenderSecureScoreControls') { throw 'HTTP 403 AuthorizationFailed: secureScoreControls/read denied' }
            [pscustomobject]@{ Name = "control-$script:currentSubscription" }
        }

        function global:Get-AzRegulatoryComplianceStandard {
            param($ErrorAction)
            $null = $ErrorAction
            if ($script:deniedDataset -eq 'DefenderRegulatoryStandards') { throw 'HTTP 403 AuthorizationFailed: regulatoryComplianceStandards/read denied' }
            [pscustomobject]@{ Name = "standard-$script:currentSubscription" }
        }

        function global:Get-AzDiagnosticSetting {
            param($ResourceId, $ErrorAction)
            $null = $ErrorAction
            if ($script:deniedDataset -eq 'SubscriptionDiagnosticSettings') { throw 'HTTP 403 AuthorizationFailed: diagnosticSettings/read denied' }
            [pscustomobject]@{ Name = "diagnostic-$script:currentSubscription"; ResourceId = $ResourceId }
        }

        function global:Get-AzPolicyState {
            param($SubscriptionId, $ErrorAction)
            $null = $ErrorAction
            if ($script:deniedDataset -eq 'PolicyComplianceStates') { throw 'HTTP 403 AuthorizationFailed: policyStates/read denied' }
            if ($SubscriptionId -eq $script:failPolicySubscription) {
                throw 'Policy Insights access denied'
            }
            [pscustomobject]@{ PolicyAssignmentName = "policy-$SubscriptionId" }
        }

        function global:Invoke-AzRestMethod {
            param($Path, $Method, $ErrorAction)
            $null = $Path, $Method, $ErrorAction
            throw 'Invoke-AzRestMethod must only be called by an explicitly configured fallback test.'
        }

        function global:Start-Sleep {
            # Records every wait in milliseconds, whether the code asked in seconds or milliseconds.
            param([int] $Milliseconds, [double] $Seconds)
            $script:sleepCalls.Add($(if ($PSBoundParameters.ContainsKey('Seconds')) { [int]($Seconds * 1000) } else { $Milliseconds }))
        }
    }

    function Clear-ScoutSweepStub {
        foreach ($name in @(
                'Get-AzContext',
                'Set-AzContext',
                'Get-AzSecurityAlert',
                'Get-AzSecurityAssessment',
                'Get-AzSecurityPricing',
                'Get-AzSecuritySecureScore',
                'Get-AzSecuritySecureScoreControl',
                'Get-AzRegulatoryComplianceStandard',
                'Get-AzDiagnosticSetting',
                'Get-AzPolicyState',
                'Invoke-AzRestMethod',
                'Start-Sleep'
            )) {
            if (Test-Path "Function:\$name") {
                Remove-Item "Function:\$name" -Force -ErrorAction SilentlyContinue
            }
        }
    }
}

Describe 'Get-ScoutSubscriptionSecurityPolicySweep integration contract' {
    BeforeEach {
        Initialize-ScoutSweepStub
    }

    AfterEach {
        Clear-ScoutSweepStub
    }

    It 'returns one complete, typed envelope per subscription' {
        $results = @(Get-ScoutSubscriptionSecurityPolicySweep -Subscriptions $script:subscriptions)

        $results.Count | Should -Be 2
        $results[0].type | Should -Be 'AZSC/Subscription/SecurityPolicySweep'
        $results[0].subscriptionId | Should -Be 'sub-1'
        $results[0].subscriptionName | Should -Be 'First subscription'
        $results[0].properties.DefenderAlerts[0].Name | Should -Be 'alert-sub-1'
        $results[0].properties.DefenderAssessments[0].Name | Should -Be 'assessment-sub-1'
        $results[0].properties.DefenderPricing[0].Name | Should -Be 'pricing-sub-1'
        $results[0].properties.DefenderSecureScores[0].Name | Should -Be 'score-sub-1'
        $results[0].properties.DefenderSecureScoreControls[0].Name | Should -Be 'control-sub-1'
        $results[0].properties.DefenderRegulatoryStandards[0].Name | Should -Be 'standard-sub-1'
        $results[0].properties.SubscriptionDiagnosticSettings[0].ResourceId | Should -Be '/subscriptions/sub-1'
        $results[0].properties.PolicyComplianceStates[0].PolicyAssignmentName | Should -Be 'policy-sub-1'
        @($results[0].properties.CollectionErrors).Count | Should -Be 0

        @($results[0].properties.PSObject.Properties.Name) | Should -Be @(
            'DefenderAlerts',
            'DefenderAssessments',
            'DefenderPricing',
            'DefenderSecureScores',
            'DefenderSecureScoreControls',
            'DefenderRegulatoryStandards',
            'SubscriptionDiagnosticSettings',
            'PolicyComplianceStates',
            'CollectionStatus',
            'CollectionErrors'
            'CollectionReasons'
            'SourceOperations'
        )
    }

    It 'enters each subscription once and restores the original context' {
        Get-ScoutSubscriptionSecurityPolicySweep -Subscriptions $script:subscriptions | Out-Null

        @($script:contextCalls) | Should -Be @('sub-1', 'sub-2', 'original-sub')
    }

    It 'isolates a failed dataset to the affected subscription' {
        $script:failPolicySubscription = 'sub-2'

        $results = @(
            Get-ScoutSubscriptionSecurityPolicySweep `
                -Subscriptions $script:subscriptions `
                -WarningAction SilentlyContinue
        )

        @($results[0].properties.PolicyComplianceStates).Count | Should -Be 1
        @($results[1].properties.PolicyComplianceStates).Count | Should -Be 0
        @($results[1].properties.DefenderAlerts).Count | Should -Be 1
        $results[1].properties.CollectionStatus.PolicyComplianceStates | Should -Be 'Unavailable'
        @($results[1].properties.CollectionErrors).Count | Should -Be 1
        $results[1].properties.CollectionErrors[0].Dataset | Should -Be 'PolicyComplianceStates'
    }

    It 'retries a transient Defender assessment failure with bounded backoff' {
        $script:retryAssessmentSubscription = 'sub-1'

        $results = @(
            Get-ScoutSubscriptionSecurityPolicySweep `
                -Subscriptions @($script:subscriptions[0])
        )

        $script:assessmentAttempts['sub-1'] | Should -Be 3
        @($script:sleepCalls) | Should -Be @(2000, 4000) -Because 'a server-side 5xx needs seconds, not milliseconds, to clear (AB#9300)'
        $results[0].properties.DefenderAssessments[0].Name | Should -Be 'assessment-sub-1'
        $results[0].properties.CollectionStatus.DefenderAssessments | Should -Be 'Success'
    }

    It 'falls back to the paged REST endpoint when Az.Security times out without losing assessment fields' {
        function global:Get-AzSecurityAssessment {
            param($ErrorAction, $ErrorVariable)
            $null = $ErrorAction, $ErrorVariable
            throw 'The request was canceled due to the configured HttpClient.Timeout of 100 seconds elapsing.'
        }
        $script:assessmentRestPaths = [System.Collections.Generic.List[string]]::new()
        function global:Invoke-AzRestMethod {
            param($Path, $Method, $ErrorAction)
            $null = $Method, $ErrorAction
            $script:assessmentRestPaths.Add($Path)
            if ($script:assessmentRestPaths.Count -eq 1) {
                return [pscustomobject]@{
                    StatusCode = 200
                    Content = @{
                        value = @(@{
                            id = '/subscriptions/sub-1/providers/Microsoft.Security/assessments/a'
                            name = 'a'
                            properties = @{
                                displayName = 'Assessment A'
                                resourceDetails = @{ id = '/subscriptions/sub-1/resourceGroups/rg/providers/Microsoft.Compute/virtualMachines/vm-1' }
                                status = @{ code = 'Unhealthy'; severity = 'High'; description = 'remediate' }
                                metadata = @{ category = @('Compute'); implementationEffort = 'Low' }
                                additionalData = @{ assessedResourceType = 'VirtualMachine' }
                            }
                        })
                        nextLink = 'https://management.azure.com/next-assessment-page'
                    } | ConvertTo-Json -Depth 10
                }
            }
            [pscustomobject]@{
                StatusCode = 200
                Content = '{"value":[{"id":"/subscriptions/sub-1/providers/Microsoft.Security/assessments/b","name":"b","properties":{"displayName":"Assessment B","status":{"code":"Healthy"}}}]}'
            }
        }

        $result = @(Get-ScoutSubscriptionSecurityPolicySweep -Subscriptions @($script:subscriptions[0]) -WarningVariable warnings -WarningAction SilentlyContinue)[0]

        @($result.properties.DefenderAssessments).Count | Should -Be 2
        $result.properties.DefenderAssessments[0].DisplayName | Should -Be 'Assessment A'
        $result.properties.DefenderAssessments[0].Status.Code | Should -Be 'Unhealthy'
        $result.properties.DefenderAssessments[0].ResourceDetails.Id | Should -Match '/vm-1$'
        $result.properties.DefenderAssessments[1].Name | Should -Be 'b'
        @($script:assessmentRestPaths) | Should -Be @(
            '/subscriptions/sub-1/providers/Microsoft.Security/assessments?api-version=2021-06-01'
            'https://management.azure.com/next-assessment-page'
        )
        $result.properties.CollectionStatus.DefenderAssessments | Should -Be 'Success'
        ($warnings -join "`n") | Should -Not -Match 'DefenderAssessments|Timeout'
    }

    It 'falls back to REST and preserves the established alert projection after an Az.Security null reference' {
        function global:Get-AzSecurityAlert {
            param($ErrorAction) $null = $ErrorAction
            throw [System.NullReferenceException]::new('Object reference not set to an instance of an object.')
        }
        function global:Invoke-AzRestMethod {
            param($Path, $Method, $ErrorAction)
            $null = $Method, $ErrorAction
            $Path | Should -Match '/subscriptions/sub-1/providers/Microsoft.Security/alerts\?api-version=2022-01-01'
            [pscustomobject]@{
                StatusCode = 200
                Content = @{
                    value = @(@{
                        id = '/alerts/alert-1'; name = 'alert-1'
                        properties = @{
                            alertDisplayName = 'REST alert'; alertType = 'Test'; severity = 'High'; status = 'Active'
                            timeGeneratedUtc = '2026-08-11T12:00:00Z'; description = 'description'
                            remediationSteps = @('step'); intent = 'Execution'; entities = @(); resourceIdentifiers = @()
                        }
                    })
                } | ConvertTo-Json -Depth 10
            }
        }

        $results = @(
            Get-ScoutSubscriptionSecurityPolicySweep `
                -Subscriptions @($script:subscriptions[0]) `
                -WarningVariable warnings `
                -WarningAction SilentlyContinue
        )

        @($results[0].properties.DefenderAlerts).Count | Should -Be 1
        $results[0].properties.DefenderAlerts[0].AlertDisplayName | Should -Be 'REST alert'
        $results[0].properties.DefenderAlerts[0].Severity | Should -Be 'High'
        $results[0].properties.DefenderAlerts[0].TimeGeneratedUtc | Should -BeOfType ([datetime])
        $results[0].properties.CollectionStatus.DefenderAlerts | Should -Be 'Success'
        ($warnings -join "`n") | Should -Not -Match 'provisioned|onboarded|DefenderAlerts'
    }

    It 'maps an authorization failure to the correct dataset without discarding its neighbours' -TestCases @(
        @{ Dataset = 'DefenderAlerts' }
        @{ Dataset = 'DefenderAssessments' }
        @{ Dataset = 'DefenderPricing' }
        @{ Dataset = 'DefenderSecureScores' }
        @{ Dataset = 'DefenderSecureScoreControls' }
        @{ Dataset = 'SubscriptionDiagnosticSettings' }
        @{ Dataset = 'PolicyComplianceStates' }
    ) {
        param($Dataset)
        $script:deniedDataset = $Dataset

        $result = @(Get-ScoutSubscriptionSecurityPolicySweep -Subscriptions @($script:subscriptions[0]) -WarningAction SilentlyContinue)[0]

        $result.properties.CollectionStatus.$Dataset | Should -Be 'Unavailable'
        @($result.properties.$Dataset).Count | Should -Be 0
        $error = @($result.properties.CollectionErrors | Where-Object Dataset -eq $Dataset)
        $error.Count | Should -Be 1
        $error[0].Message | Should -Match '403|AuthorizationFailed'
        foreach ($other in @('DefenderAlerts', 'DefenderAssessments', 'DefenderPricing', 'DefenderSecureScores', 'DefenderSecureScoreControls', 'SubscriptionDiagnosticSettings', 'PolicyComplianceStates') | Where-Object { $_ -ne $Dataset }) {
            $result.properties.CollectionStatus.$other | Should -Not -Be 'Unavailable'
        }
    }

    It 'preserves successful empty-versus-skipped status for every sweep dataset' {
        function global:Get-AzSecurityAlert { param($ErrorAction) $null = $ErrorAction }
        function global:Get-AzSecurityAssessment { param($ErrorAction, $ErrorVariable) $null = $ErrorAction, $ErrorVariable }
        function global:Get-AzSecurityPricing { param($ErrorAction, $ErrorVariable) $null = $ErrorAction, $ErrorVariable }
        function global:Get-AzSecuritySecureScore { param($ErrorAction) $null = $ErrorAction }
        function global:Get-AzSecuritySecureScoreControl { param($ErrorAction) $null = $ErrorAction }
        function global:Get-AzDiagnosticSetting { param($ResourceId, $ErrorAction) $null = $ResourceId, $ErrorAction }
        function global:Get-AzPolicyState { param($SubscriptionId, $ErrorAction) $null = $SubscriptionId, $ErrorAction }

        $result = @(Get-ScoutSubscriptionSecurityPolicySweep -Subscriptions @($script:subscriptions[0]))[0]
        foreach ($dataset in @('DefenderAlerts', 'DefenderAssessments', 'DefenderPricing', 'DefenderSecureScores', 'SubscriptionDiagnosticSettings', 'PolicyComplianceStates')) {
            $result.properties.CollectionStatus.$dataset | Should -Be 'Success'
            @($result.properties.$dataset).Count | Should -Be 0
        }
        $result.properties.CollectionStatus.DefenderSecureScoreControls | Should -Be 'Skipped'
        @($result.properties.DefenderSecureScoreControls).Count | Should -Be 0
        @($result.properties.CollectionErrors).Count | Should -Be 0
    }

    It 'treats an empty 200 REST fallback as a successful empty alert dataset' {
        function global:Get-AzSecurityAlert { param($ErrorAction) $null = $ErrorAction; throw [NullReferenceException]::new() }
        function global:Invoke-AzRestMethod {
            param($Path, $Method, $ErrorAction) $null = $Path, $Method, $ErrorAction
            [pscustomobject]@{ StatusCode = 200; Content = '{"value":[]}' }
        }

        $result = @(Get-ScoutSubscriptionSecurityPolicySweep -Subscriptions @($script:subscriptions[0]))[0]
        @($result.properties.DefenderAlerts).Count | Should -Be 0
        $result.properties.CollectionStatus.DefenderAlerts | Should -Be 'Success'
        @($result.properties.CollectionErrors | Where-Object Dataset -eq 'DefenderAlerts').Count | Should -Be 0
    }

    It 'follows Defender alert REST nextLink pages exactly once each' {
        function global:Get-AzSecurityAlert { param($ErrorAction) $null = $ErrorAction; throw [NullReferenceException]::new() }
        $script:alertRestPaths = [System.Collections.Generic.List[string]]::new()
        function global:Invoke-AzRestMethod {
            param($Path, $Method, $ErrorAction) $null = $Method, $ErrorAction
            $script:alertRestPaths.Add($Path)
            if ($script:alertRestPaths.Count -eq 1) {
                return [pscustomobject]@{ StatusCode = 200; Content = '{"value":[{"name":"a","properties":{}}],"nextLink":"https://management.azure.com/next-alert-page"}' }
            }
            [pscustomobject]@{ StatusCode = 200; Content = '{"value":[{"name":"b","properties":{}}]}' }
        }

        $result = @(Get-ScoutSubscriptionSecurityPolicySweep -Subscriptions @($script:subscriptions[0]))[0]
        @($result.properties.DefenderAlerts.Name) | Should -Be @('a', 'b')
        @($script:alertRestPaths) | Should -Be @(
            '/subscriptions/sub-1/providers/Microsoft.Security/alerts?api-version=2022-01-01'
            'https://management.azure.com/next-alert-page'
        )
    }

    It 'reports an actual REST 403 without claiming Defender onboarding is the cause' {
        function global:Get-AzSecurityAlert { param($ErrorAction) $null = $ErrorAction; throw [NullReferenceException]::new() }
        function global:Invoke-AzRestMethod {
            param($Path, $Method, $ErrorAction) $null = $Path, $Method, $ErrorAction
            throw 'HTTP 403 AuthorizationFailed: Microsoft.Security/alerts/read denied'
        }

        $result = @(Get-ScoutSubscriptionSecurityPolicySweep -Subscriptions @($script:subscriptions[0]) -WarningAction SilentlyContinue)[0]
        $result.properties.CollectionStatus.DefenderAlerts | Should -Be 'Unavailable'
        $error = @($result.properties.CollectionErrors | Where-Object Dataset -eq 'DefenderAlerts')[0]
        $error.Message | Should -Match '403|AuthorizationFailed'
        $error.Message | Should -Not -Match 'provisioned|onboarded'
    }

    It 'classifies an unregistered Microsoft.Security REST fallback as expected unavailable without a collection error' {
        function global:Get-AzSecurityAlert { param($ErrorAction) $null = $ErrorAction; throw [NullReferenceException]::new() }
        function global:Invoke-AzRestMethod {
            param($Path, $Method, $ErrorAction) $null = $Path, $Method, $ErrorAction
            throw "MissingSubscriptionRegistration: register to Microsoft.Security"
        }

        $result = @(Get-ScoutSubscriptionSecurityPolicySweep -Subscriptions @($script:subscriptions[0]))[0]
        $result.properties.CollectionStatus.DefenderAlerts | Should -Be 'Unavailable'
        @($result.properties.CollectionErrors | Where-Object Dataset -eq 'DefenderAlerts').Count | Should -Be 0
    }

    It 'treats regulatory compliance on a free-tier subscription as expected unavailable, with no warning or collection error' {
        # Field run 2026-10-05: eight of nine subscriptions raised this as a WARN on every scan.
        function global:Get-AzRegulatoryComplianceStandard {
            param($ErrorAction) $null = $ErrorAction
            throw "Regulatory compliance is not supported for subscription '00000000-0000-0000-0000-000000000001' as it has no standard pricing bundle"
        }

        $warnings = @()
        $result = @(Get-ScoutSubscriptionSecurityPolicySweep -Subscriptions @($script:subscriptions[0]) -WarningVariable warnings -WarningAction SilentlyContinue)[0]
        $result.properties.CollectionStatus.DefenderRegulatoryStandards | Should -Be 'Unavailable'
        @($result.properties.CollectionErrors | Where-Object Dataset -eq 'DefenderRegulatoryStandards').Count | Should -Be 0
        @($warnings | Where-Object { [string]$_ -match 'DefenderRegulatoryStandards' }).Count | Should -Be 0
        # The reason travels with the row so collection health can explain the empty dataset.
        $result.properties.CollectionReasons.DefenderRegulatoryStandards | Should -Match 'paid Microsoft Defender for Cloud plan'
    }

    It 'retries transient Defender alert REST failures with the shared bounded policy' {
        function global:Get-AzSecurityAlert { param($ErrorAction) $null = $ErrorAction; throw [NullReferenceException]::new() }
        $script:alertRestAttempts = 0
        function global:Invoke-AzRestMethod {
            param($Path, $Method, $ErrorAction) $null = $Path, $Method, $ErrorAction
            $script:alertRestAttempts++
            if ($script:alertRestAttempts -lt 3) { throw 'HTTP 503 ServiceUnavailable' }
            [pscustomobject]@{ StatusCode = 200; Content = '{"value":[]}' }
        }

        $result = @(Get-ScoutSubscriptionSecurityPolicySweep -Subscriptions @($script:subscriptions[0]))[0]
        $script:alertRestAttempts | Should -Be 3
        $result.properties.CollectionStatus.DefenderAlerts | Should -Be 'Success'
        @($script:sleepCalls) | Should -Be @(2000, 4000) -Because 'a server-side 5xx needs seconds, not milliseconds, to clear (AB#9300)'
    }

    It 'treats an unregistered Microsoft.Security pricing provider as unavailable, not an error' {
        $script:unregisteredPricingSubscription = 'sub-2'

        $results = @(
            Get-ScoutSubscriptionSecurityPolicySweep `
                -Subscriptions $script:subscriptions `
                -WarningVariable warnings `
                -WarningAction SilentlyContinue
        )

        @($results[1].properties.DefenderPricing).Count | Should -Be 0
        $results[1].properties.CollectionStatus.DefenderPricing | Should -Be 'Unavailable'
        @($results[1].properties.CollectionErrors).Count | Should -Be 0
        ($warnings -join "`n") | Should -Not -Match 'DefenderPricing'
        @($script:pricingErrorActions | Select-Object -Unique) | Should -Be @('SilentlyContinue')
    }

    It 'returns a skipped envelope without issuing data calls when context entry fails' {
        $script:failContextSubscription = 'sub-2'

        $results = @(
            Get-ScoutSubscriptionSecurityPolicySweep `
                -Subscriptions $script:subscriptions `
                -WarningAction SilentlyContinue
        )

        @($results[1].properties.DefenderAlerts).Count | Should -Be 0
        $results[1].properties.CollectionStatus.DefenderAlerts | Should -Be 'Skipped'
        $results[1].properties.CollectionErrors[0].Dataset | Should -Be 'Context'
        $script:assessmentAttempts.ContainsKey('sub-2') | Should -BeFalse
        $script:contextCalls[-1] | Should -Be 'original-sub'
    }

    It 'returns no rows and performs no context operations for an empty subscription list' {
        $results = @(
            Get-ScoutSubscriptionSecurityPolicySweep -Subscriptions @()
        )

        $results.Count | Should -Be 0
        $script:contextCalls.Count | Should -Be 0
    }
}

Describe 'Get-ScoutSubscriptionSecurityPolicySweep assessment prefetch' {
    BeforeAll {
        # A loopback HTTP listener stands in for Azure Resource Manager: the prefetch runs on
        # worker threads, which cannot see the stubbed Az commands.
        $script:armPort = 0
        $script:armListener = $null
        foreach ($candidate in (Get-Random -Minimum 20000 -Maximum 40000 -Count 10)) {
            try {
                $listener = [System.Net.HttpListener]::new()
                $listener.Prefixes.Add("http://localhost:$candidate/")
                $listener.Start()
                $script:armListener = $listener
                $script:armPort = $candidate
                break
            }
            catch { continue }
        }
        # Request counts per subscription, shared with the listener thread.
        $script:armHits = [hashtable]::Synchronized(@{})
        $script:armServer = [powershell]::Create()
        $null = $script:armServer.AddScript({
                param($Listener, $Port, $Hits)
                while ($Listener.IsListening) {
                    try { $context = $Listener.GetContext() } catch { break }
                    $target = $context.Request.Url.PathAndQuery
                    $status = 200
                    $hitKey = if ($target -like '/subscriptions/sub-1/*page=2*') { 'sub-1-page-2' } elseif ($target -like '/subscriptions/sub-1/*') { 'sub-1' } else { 'other' }
                    $Hits[$hitKey] = 1 + [int]$Hits[$hitKey]
                    $body = if ($target -like '/subscriptions/sub-1/*page=2*') {
                        '{"value":[{"id":"/a/sub-1/2","name":"a2","properties":{"displayName":"Second","status":{"code":"Healthy"}}}]}'
                    }
                    elseif ($target -like '/subscriptions/sub-1/*' -and $Hits['sub-1'] -eq 1) {
                        # The first answer for sub-1 is a transient gateway error; the retry succeeds.
                        $status = 502
                        '{"error":{"code":"BadGateway"}}'
                    }
                    elseif ($target -like '/subscriptions/sub-1/*') {
                        '{"value":[{"id":"/a/sub-1/1","name":"a1","properties":{"displayName":"First","status":{"code":"Unhealthy"}}}],"nextLink":"http://localhost:' + $Port + '/subscriptions/sub-1/providers/Microsoft.Security/assessments?page=2"}'
                    }
                    else {
                        $status = 500
                        '{"error":{"code":"InternalServerError"}}'
                    }
                    $bytes = [Text.Encoding]::UTF8.GetBytes($body)
                    $context.Response.StatusCode = $status
                    $context.Response.ContentType = 'application/json'
                    $context.Response.OutputStream.Write($bytes, 0, $bytes.Length)
                    $context.Response.Close()
                }
            }).AddArgument($script:armListener).AddArgument($script:armPort).AddArgument($script:armHits)
        $null = $script:armServer.BeginInvoke()
    }

    AfterAll {
        if ($script:armListener) { $script:armListener.Stop(); $script:armListener.Close() }
        if ($script:armServer) { $script:armServer.Dispose() }
    }

    BeforeEach {
        Initialize-ScoutSweepStub
        $script:tokenCalls = 0
        function global:Get-AzContext {
            param($ErrorAction)
            $null = $ErrorAction
            [pscustomobject]@{
                Subscription = [pscustomobject]@{ Id = 'original-sub' }
                Environment  = [pscustomobject]@{ ResourceManagerUrl = "http://localhost:$script:armPort/" }
            }
        }
        function global:Get-AzAccessToken {
            param($ResourceUrl, [switch]$AsSecureString, $TenantId, $ErrorAction, $WarningAction)
            $null = $ResourceUrl, $AsSecureString, $TenantId, $ErrorAction, $WarningAction
            $script:tokenCalls++
            $secureToken = [securestring]::new()
            foreach ($character in 'stub-token'.ToCharArray()) { $secureToken.AppendChar($character) }
            [pscustomobject]@{ Token = $secureToken }
        }
    }

    AfterEach {
        Clear-ScoutSweepStub
        Remove-Item 'Function:\Get-AzAccessToken' -Force -ErrorAction SilentlyContinue
    }

    It 'uses prefetched assessments, follows nextLink and leaves a failed subscription to the cmdlet' {
        $script:armListener | Should -Not -BeNullOrEmpty

        $results = @(Get-ScoutSubscriptionSecurityPolicySweep -Subscriptions $script:subscriptions -PrefetchAssessments)

        $script:tokenCalls | Should -Be 1
        $first = @($results[0].properties.DefenderAssessments)
        $first.Count | Should -Be 2
        $first[0].Id | Should -Be '/a/sub-1/1'
        $first[0].DisplayName | Should -Be 'First'
        $first[0].Status.code | Should -Be 'Unhealthy'
        $first[1].Name | Should -Be 'a2'
        $results[0].properties.CollectionStatus.DefenderAssessments | Should -Be 'Success'
        # sub-1 came from the prefetch, so the cmdlet ran only for sub-2, whose prefetch failed.
        $script:assessmentAttempts.ContainsKey('sub-1') | Should -BeFalse
        $script:assessmentAttempts['sub-2'] | Should -Be 1
        $results[1].properties.DefenderAssessments[0].Name | Should -Be 'assessment-sub-2'
    }

    It 'retries a transient prefetch answer and gives up after three attempts on a persistent failure' {
        $script:armHits.Clear()

        $results = @(Get-ScoutSubscriptionSecurityPolicySweep -Subscriptions $script:subscriptions -PrefetchAssessments)

        # sub-1: a 502, then success on the retry, so it never reaches the slow per-subscription pass.
        $script:armHits['sub-1'] | Should -Be 2
        $script:assessmentAttempts.ContainsKey('sub-1') | Should -BeFalse
        @($results[0].properties.DefenderAssessments).Count | Should -Be 2
        # sub-2 answers 500 every time: three attempts, then the per-subscription pass reads it.
        $script:armHits['other'] | Should -Be 3
        $script:assessmentAttempts['sub-2'] | Should -Be 1
    }

    It 'does not prefetch unless asked' {
        $results = @(Get-ScoutSubscriptionSecurityPolicySweep -Subscriptions $script:subscriptions)

        $script:tokenCalls | Should -Be 0
        $results[0].properties.DefenderAssessments[0].Name | Should -Be 'assessment-sub-1'
    }
}

Describe 'Get-ScoutSubscriptionSecurityPolicySweep optional-module REST fallback' {
    BeforeEach {
        Initialize-ScoutSweepStub

        # Simulate a machine without Az.Security, Az.Monitor and Az.PolicyInsights: the stubs the
        # shared initialiser created are removed and Get-Command reports the cmdlets as absent
        # even if the real modules happen to be installed where the tests run.
        $script:missingCommands = @(
            'Get-AzSecurityAlert', 'Get-AzSecurityAssessment', 'Get-AzSecurityPricing',
            'Get-AzSecuritySecureScore', 'Get-AzSecuritySecureScoreControl',
            'Get-AzRegulatoryComplianceStandard', 'Get-AzDiagnosticSetting', 'Get-AzPolicyState'
        )
        foreach ($name in $script:missingCommands) { Remove-Item "Function:\$name" -Force -ErrorAction SilentlyContinue }
        Mock Get-Command { $null } -ParameterFilter { $Name -in $script:missingCommands }

        $script:restCalls = [System.Collections.Generic.List[string]]::new()
        $script:policyPages = 0
        $script:pricingResponse = $null
        function global:Invoke-AzRestMethod {
            param($Path, $Method, $ErrorAction)
            $null = $ErrorAction
            $script:restCalls.Add("$Method $Path")
            $content = $null
            if ($Path -match 'Microsoft\.Security/alerts\?') { $content = '{"value":[]}' }
            elseif ($Path -match 'Microsoft\.Security/assessments\?') { $content = '{"value":[{"id":"/a/1","name":"a1","properties":{"displayName":"Assessment 1","status":{"code":"Unhealthy"}}}]}' }
            elseif ($Path -match 'Microsoft\.Security/pricings\?') {
                if ($null -ne $script:pricingResponse) { return $script:pricingResponse }
                $content = '{"value":[{"id":"/subscriptions/sub-1/providers/Microsoft.Security/pricings/VirtualMachines","name":"VirtualMachines","type":"Microsoft.Security/pricings","properties":{"pricingTier":"Standard","subPlan":"P2","freeTrialRemainingTime":"P30D","deprecated":false,"extensions":[{"name":"AgentlessScanning","isEnabled":"True","operationStatus":{"code":"Succeeded"}}]}}]}'
            }
            elseif ($Path -match 'Microsoft\.Security/secureScoreControls\?') {
                $content = '{"value":[{"id":"/c/1","name":"c1","properties":{"displayName":"Enable MFA","healthyResourceCount":1,"unhealthyResourceCount":2,"notApplicableResourceCount":3,"weight":4,"score":{"current":2.5,"max":10,"percentage":0.25},"definition":{"id":"/d/1","name":"d1","properties":{"displayName":"Enable MFA","maxScore":10,"assessmentDefinitions":[{"id":"/providers/Microsoft.Security/assessmentMetadata/abc"}]}}}}]}'
            }
            elseif ($Path -match 'Microsoft\.Security/secureScores\?') {
                $content = '{"value":[{"id":"/s/ascScore","name":"ascScore","properties":{"displayName":"ASC score","weight":67,"score":{"current":23.5,"max":39,"percentage":0.6026}}}]}'
            }
            elseif ($Path -match 'regulatoryComplianceStandards\?') {
                $content = '{"value":[{"id":"/r/pci","name":"PCI-DSS-3.2","properties":{"state":"Failed","passedControls":7,"failedControls":4,"skippedControls":1,"unsupportedControls":2}}]}'
            }
            elseif ($Path -match 'Microsoft\.Insights/diagnosticSettings\?') {
                $content = '{"value":[{"id":"subscriptions/sub-1/providers/AzureResourceManager/diagnosticSettings/ds1","name":"ds1","properties":{"workspaceId":"/w/ws1","logs":[{"category":"Security","enabled":true},{"category":"Policy","enabled":false}]}}]}'
            }
            elseif ($Path -match 'PolicyInsights/policyStates/latest/queryResults') {
                $script:policyPages++
                if ($script:policyPages -eq 1) {
                    $content = '{"@odata.context":"x","value":[{"@odata.id":null,"policyAssignmentName":"assign-1","complianceState":"NonCompliant","isCompliant":false,"resourceId":"/r/1","timestamp":"2026-01-02T03:04:05Z"}],"@odata.nextLink":"https://management.azure.com/subscriptions/sub-1/providers/Microsoft.PolicyInsights/policyStates/latest/queryResults?api-version=2019-10-01&$skiptoken=tok"}'
                }
                else {
                    $content = '{"value":[{"policyAssignmentName":"assign-2","complianceState":"Compliant","isCompliant":true,"resourceId":"/r/2"}]}'
                }
            }
            else { throw "Unexpected REST path $Path" }
            [pscustomobject]@{ StatusCode = 200; Content = $content }
        }
    }

    AfterEach {
        Clear-ScoutSweepStub
    }

    It 'reads every dataset through ARM REST in the shape the cmdlet objects carry' {
        $result = @(Get-ScoutSubscriptionSecurityPolicySweep -Subscriptions @($script:subscriptions[0]) -WarningAction SilentlyContinue)[0]
        $p = $result.properties

        @($p.CollectionErrors).Count | Should -Be 0
        foreach ($dataset in @('DefenderAlerts', 'DefenderAssessments', 'DefenderPricing', 'DefenderSecureScores', 'DefenderSecureScoreControls', 'DefenderRegulatoryStandards', 'SubscriptionDiagnosticSettings', 'PolicyComplianceStates')) {
            $p.CollectionStatus.$dataset | Should -Be 'Success'
        }

        $p.DefenderPricing[0].Name | Should -Be 'VirtualMachines'
        $p.DefenderPricing[0].PricingTier | Should -Be 'Standard'
        $p.DefenderPricing[0].SubPlan | Should -Be 'P2'
        $p.DefenderPricing[0].FreeTrialRemainingTime | Should -BeOfType ([timespan])
        $p.DefenderPricing[0].FreeTrialRemainingTime.TotalDays | Should -Be 30
        $p.DefenderPricing[0].Extensions[0].Name | Should -Be 'AgentlessScanning'
        $p.DefenderPricing[0].Extensions[0].IsEnabled | Should -Be 'True'

        $p.DefenderSecureScores[0].Name | Should -Be 'ascScore'
        $p.DefenderSecureScores[0].CurrentScore | Should -Be 23.5
        $p.DefenderSecureScores[0].MaxScore | Should -Be 39
        $p.DefenderSecureScores[0].Percentage | Should -Be 0.6026

        $p.DefenderSecureScoreControls[0].DisplayName | Should -Be 'Enable MFA'
        $p.DefenderSecureScoreControls[0].Score.Max | Should -Be 10
        $p.DefenderSecureScoreControls[0].UnhealthyResourceCount | Should -Be 2
        $p.DefenderSecureScoreControls[0].Definition.AssessmentDefinitions[0].Id | Should -Match 'assessmentMetadata/abc$'

        $p.DefenderRegulatoryStandards[0].Name | Should -Be 'PCI-DSS-3.2'
        $p.DefenderRegulatoryStandards[0].State | Should -Be 'Failed'
        $p.DefenderRegulatoryStandards[0].PassedControls | Should -Be 7
        $p.DefenderRegulatoryStandards[0].UnsupportedControls | Should -Be 2

        $p.SubscriptionDiagnosticSettings[0].Name | Should -Be 'ds1'
        $p.SubscriptionDiagnosticSettings[0].WorkspaceId | Should -Be '/w/ws1'
        @($p.SubscriptionDiagnosticSettings[0].Logs).Count | Should -Be 2
        $p.SubscriptionDiagnosticSettings[0].Logs[0].Category | Should -Be 'Security'
        $p.SubscriptionDiagnosticSettings[0].Logs[0].Enabled | Should -BeTrue
        $p.SubscriptionDiagnosticSettings[0].Logs[0].RetentionPolicy.Days | Should -Be 0

        $p.DefenderAssessments[0].DisplayName | Should -Be 'Assessment 1'
        $p.DefenderAssessments[0].Status.Code | Should -Be 'Unhealthy'

        ($p.SourceOperations | Where-Object Dataset -eq 'DefenderPricing').Operation | Should -Match 'ARM REST.*Az\.Security not installed'
    }

    It 'follows policy-state nextLink pages with POST and drops OData annotations' {
        $result = @(Get-ScoutSubscriptionSecurityPolicySweep -Subscriptions @($script:subscriptions[0]) -WarningAction SilentlyContinue)[0]

        $states = @($result.properties.PolicyComplianceStates)
        @($states.PolicyAssignmentName) | Should -Be @('assign-1', 'assign-2')
        $states[0].ComplianceState | Should -Be 'NonCompliant'
        $states[0].IsCompliant | Should -BeFalse
        @($states[0].PSObject.Properties.Name | Where-Object { $_ -match 'odata' }).Count | Should -Be 0

        $policyCalls = @($script:restCalls | Where-Object { $_ -match 'PolicyInsights' })
        $policyCalls.Count | Should -Be 2
        $policyCalls[0] | Should -Be 'POST /subscriptions/sub-1/providers/Microsoft.PolicyInsights/policyStates/latest/queryResults?api-version=2019-10-01'
        $policyCalls[1] | Should -Be 'POST /subscriptions/sub-1/providers/Microsoft.PolicyInsights/policyStates/latest/queryResults?api-version=2019-10-01&$skiptoken=tok'
    }

    It 'issues only read requests (GET, plus POST for the policy-state query)' {
        Get-ScoutSubscriptionSecurityPolicySweep -Subscriptions @($script:subscriptions[0]) -WarningAction SilentlyContinue | Out-Null

        foreach ($call in $script:restCalls) {
            if ($call -match 'PolicyInsights') { $call | Should -Match '^POST ' }
            else { $call | Should -Match '^GET ' }
        }
    }

    It 'warns once per sweep, not once per subscription, naming the modules and the fallback' {
        $results = @(Get-ScoutSubscriptionSecurityPolicySweep -Subscriptions $script:subscriptions -WarningVariable warnings -WarningAction SilentlyContinue)

        $results.Count | Should -Be 2
        @($warnings).Count | Should -Be 1
        $text = [string]$warnings[0]
        $text | Should -Match 'Az\.Security'
        $text | Should -Match 'Az\.Monitor'
        $text | Should -Match 'Az\.PolicyInsights'
        $text | Should -Match 'ARM REST'
        $text | Should -Not -Match 'is not recognized'
        # Both subscriptions were still read.
        @($script:restCalls | Where-Object { $_ -match 'sub-2/providers/Microsoft\.Security/pricings' }).Count | Should -Be 1
    }

    It 'says "not installed", not "test stand-in", when the prefetch is skipped for a missing module' {
        $output = @(Get-ScoutSubscriptionSecurityPolicySweep -Subscriptions $script:subscriptions -Verbose -WarningAction SilentlyContinue 4>&1)
        $verbose = @($output | Where-Object { $_ -is [System.Management.Automation.VerboseRecord] } | ForEach-Object { [string]$_.Message })

        @($verbose | Where-Object { $_ -match 'Az\.Security module is not installed' }).Count | Should -BeGreaterThan 0
        @($verbose | Where-Object { $_ -match 'Az\.PolicyInsights module is not installed' }).Count | Should -BeGreaterThan 0
        @($verbose | Where-Object { $_ -match 'stand-in' }).Count | Should -Be 0
    }

    It 'still classifies an unregistered Microsoft.Security provider on the REST path as expected unavailable' {
        $script:pricingResponse = [pscustomobject]@{
            StatusCode = 409
            Content    = '{"error":{"code":"MissingSubscriptionRegistration","message":"Please register to Microsoft.Security in order to view your security status"}}'
        }

        $result = @(Get-ScoutSubscriptionSecurityPolicySweep -Subscriptions @($script:subscriptions[0]) -WarningVariable warnings -WarningAction SilentlyContinue)[0]

        $result.properties.CollectionStatus.DefenderPricing | Should -Be 'Unavailable'
        @($result.properties.CollectionErrors | Where-Object Dataset -eq 'DefenderPricing').Count | Should -Be 0
        ($warnings -join "`n") | Should -Not -Match "'DefenderPricing' failed"
    }

    It 'reports a REST 403 against the affected dataset only' {
        $script:pricingResponse = [pscustomobject]@{ StatusCode = 403; Content = '{"error":{"code":"AuthorizationFailed"}}' }

        $result = @(Get-ScoutSubscriptionSecurityPolicySweep -Subscriptions @($script:subscriptions[0]) -WarningAction SilentlyContinue)[0]

        $result.properties.CollectionStatus.DefenderPricing | Should -Be 'Unavailable'
        $result.properties.CollectionErrors[0].Message | Should -Match '403|AuthorizationFailed'
        $result.properties.CollectionStatus.DefenderSecureScores | Should -Be 'Success'
    }
}

Describe 'Get-ScoutSubscriptionSecurityPolicySweep with the optional cmdlets present' {
    BeforeEach { Initialize-ScoutSweepStub }
    AfterEach { Clear-ScoutSweepStub }

    It 'emits no module warning and never calls ARM REST' {
        $results = @(Get-ScoutSubscriptionSecurityPolicySweep -Subscriptions $script:subscriptions -WarningVariable warnings)

        $results.Count | Should -Be 2
        @($warnings).Count | Should -Be 0
        $results[0].properties.DefenderPricing[0].Name | Should -Be 'pricing-sub-1'
        ($results[0].properties.SourceOperations | Where-Object Dataset -eq 'DefenderPricing').Operation | Should -Be 'Get-AzSecurityPricing'
    }
}
