#Requires -Version 7.0
#Requires -Modules Pester

<#
    Pester tests for src/collect/Get-ScoutRawInventory.ps1 (AB#5639/5642, Epic AB#5638).

    Search-AzGraph is mocked throughout -- no live Azure connection is made.
#>

BeforeAll {
    # Invoke-Collect always performs these two non-ARG sweeps. Keep fake
    # subscriptions and tenants inside the test process.
    function Get-ScoutDefenderPlanSweep {
        param([object[]] $Subscriptions)
        $null = $Subscriptions
        return @()
    }

    function Get-ScoutExternalIdentitiesPolicy {
        param([string] $TenantID)
        $null = $TenantID
        return [pscustomobject]@{ Collected = $false }
    }

    # Get-ScoutRawInventory performs these non-ARG phases by default. Keep this unit suite
    # offline and phase-local: tests that own one of these helpers define a narrower shadow in
    # their It block, while the helper-lifetime tests explicitly remove the command they need to
    # exercise through the dynamic loader.
    function Get-ScoutApiResources {
        param(
            [object[]] $Subscriptions,
            [string] $AzureEnvironment,
            [switch] $SkipPolicy,
            [switch] $DefinitionsOnly,
            [switch] $SkipManagedIdentities
        )
        $null = $Subscriptions, $AzureEnvironment, $SkipPolicy, $DefinitionsOnly, $SkipManagedIdentities
        return @()
    }

    function ConvertTo-ScoutManagementGroupHierarchy {
        param($Root)
        $null = $Root
        return @()
    }

    function Get-ScoutTenantWideResource {
        param([object[]] $ApiResources)
        $null = $ApiResources
        return @()
    }

    function ConvertTo-ScoutArcSiteResource {
        param([object[]] $ApiResources)
        $null = $ApiResources
        return @()
    }

    function ConvertTo-ScoutAvdAzureLocalSessionHost {
        param([object[]] $Resources)
        $null = $Resources
        return @()
    }

    function Get-ScoutOutageResource {
        param([object[]] $Resources)
        $null = $Resources
        return @()
    }

    function Get-ScoutGovernanceDataset {
        param([object[]] $Subscriptions, [string] $ManagementGroupId)
        $null = $Subscriptions, $ManagementGroupId
        return [pscustomobject]@{
            roleAssignments   = @()
            roleDefinitions   = @()
            policyAssignments = @()
            budgets           = @()
            resourceLocks     = @()
        }
    }

    $root = Split-Path $PSScriptRoot -Parent
    function Import-Module {         [Diagnostics.CodeAnalysis.SuppressMessage('PSAvoidOverwritingBuiltInCmdlets', '', Justification = 'Intentional local override of a built-in cmdlet to stub Azure/PowerShell calls for the test -- this is the point of the mock.')]
        [Diagnostics.CodeAnalysis.SuppressMessage('PSReviewUnusedParameter', '', Justification = 'Mock/shadow function must declare the full real-cmdlet signature so PowerShell parameter binding accepts every argument the code under test passes; not every parameter is exercised by this test.')]
param([Parameter(ValueFromRemainingArguments)] $Rest) }
    . "$root/src/collect/Get-ScoutRawInventory.ps1"
    . "$root/src/collect/ConvertFrom-ScoutInventory.ps1"
    . "$root/src/collect/Invoke-Collect.ps1"

    function New-MockSubscriptionRow {
        param([string] $Id)
        [pscustomobject]@{ id = "/subscriptions/$Id"; name = "sub-$Id"; type = 'microsoft.resources/subscriptions'; subscriptionId = $Id; properties = [pscustomobject]@{ state = 'Enabled' } }
    }
}

Describe 'Get-ScoutRawInventory -- optional helper lifetime' {
    AfterAll {
        # The helper-lifetime cases must begin without this command so they can exercise the
        # loader. Install the suite's inert converter only after that contract is proven.
        Set-Item Function:script:ConvertTo-ScoutGovernanceResource -Force -Value {
            param([object] $Governance, [object[]] $Subscriptions)
            $null = $Governance, $Subscriptions
            return @()
        }
    }

    It 'keeps a dynamically dot-sourced helper for the phase and removes it before returning' {
        Remove-Item Function:script:Get-ScoutArmChildResource -ErrorAction SilentlyContinue
        function Search-AzGraph {
            param([string] $Query, [Parameter(ValueFromRemainingArguments)] $Rest)
            $null = $Query
            $null = $Rest
            return @()
        }

        $result = Get-ScoutRawInventory `
            -IncludeArmChildResources `
            -ArmChildDataset @('MLComputes', 'MLDatasets') `
            -WarningAction SilentlyContinue

        Get-Command Get-ScoutArmChildResource -CommandType Function -ErrorAction SilentlyContinue |
            Should -BeNullOrEmpty
        @($result.CollectionHealth | Where-Object {
                $_.PSObject.Properties['Source'] -and [string]$_.Source -eq 'ARM Child' -and
                $_.PSObject.Properties['Operation'] -and [string]$_.Operation -eq 'Sweep'
            }).Count | Should -Be 0
    }

    It 'loads private companion functions for the opted-in phase and removes the complete set afterward' {
        Remove-Item Function:script:ConvertTo-ScoutGovernanceResource -ErrorAction SilentlyContinue
        Remove-Item Function:script:Get-ScoutGovernanceValue -ErrorAction SilentlyContinue
        function Search-AzGraph { param([Parameter(ValueFromRemainingArguments)]$Rest) $null = $Rest; @() }
        function Get-ScoutGovernanceDataset {
            param([Parameter(ValueFromRemainingArguments)]$Rest)
            $null = $Rest
            [pscustomobject]@{ roleAssignments=@(); roleDefinitions=@(); policyAssignments=@(); budgets=@(); resourceLocks=@() }
        }

        $result = Get-ScoutRawInventory -WarningAction SilentlyContinue

        @($result.CollectionHealth | Where-Object Dataset -eq 'Governance').Count | Should -Be 0
        Get-Command ConvertTo-ScoutGovernanceResource -CommandType Function -ErrorAction SilentlyContinue | Should -BeNullOrEmpty
        Get-Command Get-ScoutGovernanceValue -CommandType Function -ErrorAction SilentlyContinue | Should -BeNullOrEmpty
    }
}

Describe 'Get-ScoutRawInventory -- table coverage' {
    It 'always queries resources, networkresources and resourcecontainers' {
        $script:queries = @()
        function Search-AzGraph {
                        [Diagnostics.CodeAnalysis.SuppressMessage('PSReviewUnusedParameter', '', Justification = 'Mock/shadow function must declare the full real-cmdlet signature so PowerShell parameter binding accepts every argument the code under test passes; not every parameter is exercised by this test.')]
param([string] $Query, [int] $First, [string] $SkipToken, [string] $ManagementGroup, [string[]] $Subscription, [string] $ErrorAction)
            $script:queries += $Query
            return @()
        }
        Get-ScoutRawInventory | Out-Null
        ($script:queries -join "`n") | Should -Match '(?m)^resources\b'
        ($script:queries -join "`n") | Should -Match '(?m)^networkresources\b'
        ($script:queries -join "`n") | Should -Match '(?m)^resourcecontainers\b'
    }

    It 'does not query SupportResources/recoveryservicesresources/desktopvirtualizationresources/advisorresources/securityresources unless asked' {
        $script:queries = @()
        function Search-AzGraph {
                        [Diagnostics.CodeAnalysis.SuppressMessage('PSReviewUnusedParameter', '', Justification = 'Mock/shadow function must declare the full real-cmdlet signature so PowerShell parameter binding accepts every argument the code under test passes; not every parameter is exercised by this test.')]
param([string] $Query, [int] $First, [string] $SkipToken, [string] $ManagementGroup, [string[]] $Subscription, [string] $ErrorAction)
            $script:queries += $Query
            return @()
        }
        Get-ScoutRawInventory | Out-Null
        ($script:queries -join "`n") | Should -Not -Match '(?m)^SupportResources\b'
        ($script:queries -join "`n") | Should -Not -Match '(?m)^recoveryservicesresources\b'
        ($script:queries -join "`n") | Should -Not -Match '(?m)^desktopvirtualizationresources\b'
        ($script:queries -join "`n") | Should -Not -Match '(?m)^advisorresources\b'
        ($script:queries -join "`n") | Should -Not -Match '(?m)^securityresources\b'
    }

    It 'queries every extra table when every -Include switch is supplied' {
        $script:queries = @()
        function Search-AzGraph {
                        [Diagnostics.CodeAnalysis.SuppressMessage('PSReviewUnusedParameter', '', Justification = 'Mock/shadow function must declare the full real-cmdlet signature so PowerShell parameter binding accepts every argument the code under test passes; not every parameter is exercised by this test.')]
param([string] $Query, [int] $First, [string] $SkipToken, [string] $ManagementGroup, [string[]] $Subscription, [string] $ErrorAction)
            $script:queries += $Query
            return @()
        }
        Get-ScoutRawInventory -IncludeSupportResources -IncludeBackupResources -IncludeDesktopVirtualization -IncludeAdvisories -IncludeSecurityCenter | Out-Null
        ($script:queries -join "`n") | Should -Match '(?m)^SupportResources\b'
        ($script:queries -join "`n") | Should -Match '(?m)^recoveryservicesresources\b'
        ($script:queries -join "`n") | Should -Match '(?m)^desktopvirtualizationresources\b'
        ($script:queries -join "`n") | Should -Match '(?m)^advisorresources\b'
        ($script:queries -join "`n") | Should -Match '(?m)^securityresources\b'
    }

    It 'projects only report-consumed Defender fields and uses a payload-safe page size' {
        $script:securityQueries = [System.Collections.Generic.List[object]]::new()
        function Search-AzGraph {
            param([string] $Query, [int] $First, [Parameter(ValueFromRemainingArguments)] $Rest)
            $null = $Rest
            if ($Query -match '^securityresources\b') {
                $script:securityQueries.Add([pscustomobject]@{Query=$Query;First=$First})
            }
            return @()
        }

        Get-ScoutRawInventory -IncludeSecurityCenter | Out-Null

        $assessmentQuery = @($script:securityQueries | Where-Object Query -match 'microsoft\.security/assessments')[0]
        $assessmentQuery.First | Should -Be 200
        $assessmentQuery.Query | Should -Match '\|\s*project\s+id,name,type,tenantId,resourceGroup,subscriptionId,properties=bag_pack'
        $assessmentQuery.Query | Should -Match 'resourceDetails'
        $assessmentQuery.Query | Should -Match 'remediationDescription'
        $assessmentQuery.Query | Should -Not -Match '\|\s*project\s+\$columns'
        @($script:securityQueries | Where-Object Query -match 'microsoft\.security/attackpaths').Count | Should -Be 1
        # Resource Graph keys are case-sensitive and Defender stores the assessed resource as `Id`.
        $assessmentQuery.Query | Should -Match ([regex]::Escape('tostring(properties.resourceDetails.Id)'))
    }

    It 'drops Defender findings for top-level resources the unfiltered sweep no longer returns' {
        $live = '/subscriptions/s1/resourceGroups/rg/providers/Microsoft.Compute/virtualMachines/vm-live'
        $deleted = '/subscriptions/s1/resourceGroups/rg/providers/Microsoft.HybridCompute/machines/arc-deleted'
        $child = '/subscriptions/s1/resourceGroups/rg/providers/Microsoft.Sql/servers/sql1/databases/db1'
        $otherSubscription = '/subscriptions/s2/resourceGroups/rg/providers/Microsoft.HybridCompute/machines/arc-unswept'
        function Search-AzGraph {
            param([string] $Query, [int] $First, [Parameter(ValueFromRemainingArguments)] $Rest)
            $null = $First, $Rest
            if ($Query -match '^resourcecontainers\b') { return @(New-MockSubscriptionRow -Id 's1') }
            if ($Query -match '^resources\b') {
                return @([pscustomobject]@{ id = $live; name = 'vm-live'; type = 'microsoft.compute/virtualmachines'; subscriptionId = 's1' })
            }
            if ($Query -match '^securityresources\b' -and $Query -match 'microsoft\.security/assessments') {
                return @(foreach ($target in @($live, $deleted, $child, $otherSubscription, '/subscriptions/s1')) {
                        [pscustomobject]@{
                            id         = "$target/providers/Microsoft.Security/assessments/a"
                            type       = 'microsoft.security/assessments'
                            properties = [pscustomobject]@{ resourceDetails = [pscustomobject]@{ id = $target.ToUpperInvariant() -replace '^/SUBSCRIPTIONS', '/subscriptions' } }
                        }
                    })
            }
            return @()
        }

        $inventory = Get-ScoutRawInventory -IncludeSecurityCenter

        $kept = @($inventory.Security | ForEach-Object { [string]$_.properties.resourceDetails.id })
        $kept.Count | Should -Be 4
        $kept -join "`n" | Should -Not -Match '(?i)arc-deleted'
        $kept -join "`n" | Should -Match '(?i)vm-live'
        $kept -join "`n" | Should -Match '(?i)databases/db1'
        $kept -join "`n" | Should -Match '(?i)arc-unswept'
    }

    It 'keeps every Defender finding when the resource sweep is filtered by type' {
        function Search-AzGraph {
            param([string] $Query, [int] $First, [Parameter(ValueFromRemainingArguments)] $Rest)
            $null = $First, $Rest
            if ($Query -match '^resourcecontainers\b') { return @(New-MockSubscriptionRow -Id 's1') }
            if ($Query -match '^securityresources\b' -and $Query -match 'microsoft\.security/assessments') {
                return @([pscustomobject]@{
                        id         = '/subscriptions/s1/resourceGroups/rg/providers/Microsoft.HybridCompute/machines/arc-1/providers/Microsoft.Security/assessments/a'
                        type       = 'microsoft.security/assessments'
                        properties = [pscustomobject]@{ resourceDetails = [pscustomobject]@{ id = '/subscriptions/s1/resourceGroups/rg/providers/Microsoft.HybridCompute/machines/arc-1' } }
                    })
            }
            return @()
        }

        $inventory = Get-ScoutRawInventory -IncludeSecurityCenter -ResourceTypes @('microsoft.compute/virtualmachines')

        @($inventory.Security).Count | Should -Be 1
    }

    It 'returns the Start-AZTIGraphExtraction-compatible shape' {
        function Search-AzGraph {             [Diagnostics.CodeAnalysis.SuppressMessage('PSReviewUnusedParameter', '', Justification = 'Mock/shadow function must declare the full real-cmdlet signature so PowerShell parameter binding accepts every argument the code under test passes; not every parameter is exercised by this test.')]
param([Parameter(ValueFromRemainingArguments)] $Rest) return @() }
        $result = Get-ScoutRawInventory
        $result.PSObject.Properties.Name | Should -Contain 'Resources'
        $result.PSObject.Properties.Name | Should -Contain 'ResourceContainers'
        $result.PSObject.Properties.Name | Should -Contain 'Advisories'
        $result.PSObject.Properties.Name | Should -Contain 'Security'
    }

    It 'derives query scope only from enabled subscription container rows' {
        $script:scopedCalls = [System.Collections.Generic.List[object]]::new()
        function Search-AzGraph {
            param([string] $Query, [string[]] $Subscription, [Parameter(ValueFromRemainingArguments)] $Rest)
            $null = $Rest
            if ($Query -match '^resourcecontainers\b') {
                return @(
                    [pscustomobject]@{ id='/subscriptions/enabled-sub'; name='Enabled'; type='microsoft.resources/subscriptions'; subscriptionId='enabled-sub'; properties=[pscustomobject]@{ state='Enabled' } }
                    [pscustomobject]@{ id='/subscriptions/disabled-sub'; name='Disabled'; type='microsoft.resources/subscriptions'; subscriptionId='disabled-sub'; properties=[pscustomobject]@{ state='Disabled' } }
                )
            }
            $script:scopedCalls.Add(@($Subscription))
            return @()
        }

        $result = Get-ScoutRawInventory

        @($script:scopedCalls).Count | Should -BeGreaterThan 0
        foreach ($scope in $script:scopedCalls) { @($scope) | Should -Be @('enabled-sub') }
        @($result.ResourceContainers | Where-Object subscriptionId -eq 'disabled-sub').Count | Should -Be 1
    }

    It 'does not invoke optional non-ARG helpers unless their switches are supplied' {
        $script:armChildCalls = 0
        $script:subscriptionSweepCalls = 0
        $script:operationalEnrichmentCalls = 0
        function Get-ScoutArmChildResource { $script:armChildCalls++ }
        function Get-ScoutSubscriptionSecurityPolicySweep { $script:subscriptionSweepCalls++ }
        function Get-ScoutOperationalCollectorEnrichment { $script:operationalEnrichmentCalls++ }
        function Search-AzGraph {             [Diagnostics.CodeAnalysis.SuppressMessage('PSReviewUnusedParameter', '', Justification = 'Mock/shadow function must declare the full real-cmdlet signature so PowerShell parameter binding accepts every argument the code under test passes; not every parameter is exercised by this test.')]
param([Parameter(ValueFromRemainingArguments)] $Rest) return @() }

        Get-ScoutRawInventory | Out-Null

        $script:armChildCalls | Should -Be 0
        $script:subscriptionSweepCalls | Should -Be 0
        $script:operationalEnrichmentCalls | Should -Be 0
    }

    It 'DOES invoke the tenant-wide helper, because it is not optional' {
        # Deliberately split out of the test above rather than left in it with a flipped number.
        # Tenant-wide collection used to sit behind a switch and now does not (AB#6755): the four
        # datasets it produces are what a governance assessment scores, and an assessment reading
        # an empty array reports a false pass. There is no switch to supply.
        $script:tenantWideCalls = 0
        function Get-ScoutTenantWideResource {             [Diagnostics.CodeAnalysis.SuppressMessage('PSReviewUnusedParameter', '', Justification = 'Mock/shadow function must declare the full real-cmdlet signature so PowerShell parameter binding accepts every argument the code under test passes; not every parameter is exercised by this test.')]
param([object[]] $ApiResources) $script:tenantWideCalls++ }
        function Get-ScoutApiResources {             [Diagnostics.CodeAnalysis.SuppressMessage('PSReviewUnusedParameter', '', Justification = 'Mock/shadow function must declare the full real-cmdlet signature so PowerShell parameter binding accepts every argument the code under test passes; not every parameter is exercised by this test.')]
            [Diagnostics.CodeAnalysis.SuppressMessage('PSUseSingularNouns', '', Justification = 'Name matches the real collector/API/fixture noun (often already plural in the product surface, e.g. ManagementGroups); renaming would break the shadow/mocked signature or the fixture-name convention used across this suite.')]
param([Parameter(ValueFromRemainingArguments)] $Rest) @() }
        function ConvertTo-ScoutManagementGroupHierarchy {             [Diagnostics.CodeAnalysis.SuppressMessage('PSReviewUnusedParameter', '', Justification = 'Mock/shadow function must declare the full real-cmdlet signature so PowerShell parameter binding accepts every argument the code under test passes; not every parameter is exercised by this test.')]
param($Root) @() }
        function Search-AzGraph {             [Diagnostics.CodeAnalysis.SuppressMessage('PSReviewUnusedParameter', '', Justification = 'Mock/shadow function must declare the full real-cmdlet signature so PowerShell parameter binding accepts every argument the code under test passes; not every parameter is exercised by this test.')]
param([Parameter(ValueFromRemainingArguments)] $Rest) return @() }

        Get-ScoutRawInventory | Out-Null

        $script:tenantWideCalls | Should -Be 1
    }
}

Describe 'Get-ScoutRawInventory -- optional synthetic resource envelopes' {
    BeforeEach {
        function Search-AzGraph {
                        [Diagnostics.CodeAnalysis.SuppressMessage('PSReviewUnusedParameter', '', Justification = 'Mock/shadow function must declare the full real-cmdlet signature so PowerShell parameter binding accepts every argument the code under test passes; not every parameter is exercised by this test.')]
param([string] $Query, [int] $First, [string] $SkipToken, [string] $ManagementGroup, [string[]] $Subscription, [string] $ErrorAction)
            if ($Query -match '^resourcecontainers\b') { return @((New-MockSubscriptionRow -Id 'sub-1')) }
            if ($Query -match '^resources\b') {
                return @([pscustomobject]@{
                        id = '/subscriptions/sub-1/resourceGroups/rg/providers/Microsoft.MachineLearningServices/workspaces/ml-one'
                        name = 'ml-one'; type = 'microsoft.machinelearningservices/workspaces'; subscriptionId = 'sub-1'
                        resourceGroup = 'rg'; kind = $null; properties = [pscustomobject]@{}
                    })
            }
            return @()
        }
    }

    It 'appends ARM child rows exactly once when requested' {
        $script:armChildInputs = @()
        function Get-ScoutArmChildResource {
            param([object[]] $Resources, [string[]] $Dataset, [System.Collections.IList] $CollectionHealth)
            $null = $Dataset, $CollectionHealth
            $script:armChildInputs += , @($Resources)
            [pscustomobject]@{ id = 'synthetic-child'; type = 'AZSC/ARMChild/MLComputes'; properties = @() }
        }

        $result = Get-ScoutRawInventory -IncludeArmChildResources

        $script:armChildInputs.Count | Should -Be 1
        @($result.Resources | Where-Object id -eq 'synthetic-child').Count | Should -Be 1
    }

    It 'merges ARM-child failures into source health without dropping successful rows' {
        function Get-ScoutArmChildResource {
            param([object[]] $Resources, [string[]] $Dataset, [System.Collections.IList] $CollectionHealth)
            $null = $Resources, $Dataset
            [void]$CollectionHealth.Add([pscustomobject]@{
                    Dataset = 'MLComputes'; Status = 'Unavailable'; Reason = 'simulated child denial'
                    ResourceTypes = @('AZSC/ARMChild/MLComputes')
                })
            [pscustomobject]@{ id = 'synthetic-child'; type = 'AZSC/ARMChild/MLComputes'; properties = @() }
        }

        $result = Get-ScoutRawInventory -IncludeArmChildResources -ArmChildDataset MLComputes

        @($result.Resources | Where-Object id -eq 'synthetic-child').Count | Should -Be 1
        $health = @($result.CollectionHealth | Where-Object SourceDataset -eq 'MLComputes')
        @($health).Count | Should -Be 1
        $health[0].Dataset | Should -Be 'Resources'
        $health[0].Source | Should -Be 'ARM Child'
        $health[0].Status | Should -Be 'Unavailable'
        $health[0].Collectors | Should -Contain 'AI/MLComputes'
    }

    It 'records source health when the ARM-child helper fails before returning per-dataset health' {
        function Get-ScoutArmChildResource {
            param([object[]] $Resources, [string[]] $Dataset, [System.Collections.IList] $CollectionHealth)
            $null = $Resources, $Dataset, $CollectionHealth
            throw 'simulated helper failure'
        }

        $result = Get-ScoutRawInventory -IncludeArmChildResources -ArmChildDataset MLComputes -WarningAction SilentlyContinue

        $health = @($result.CollectionHealth | Where-Object { $_.Source -eq 'ARM Child' -and $_.Operation -eq 'Sweep' })
        @($health).Count | Should -Be 1
        $health[0].Dataset | Should -Be 'Resources'
        $health[0].SourceDataset | Should -Be 'MLComputes'
        $health[0].Status | Should -Be 'Failed'
        $health[0].ResourceTypes | Should -Be @('AZSC/ARMChild/MLComputes')
        $health[0].Collectors | Should -Contain 'AI/MLComputes'
    }

    It 'appends one subscription security/policy envelope per resolved subscription when requested' {
        $script:sweepSubscriptions = @()
        function Get-ScoutSubscriptionSecurityPolicySweep {
            param([object[]] $Subscriptions)
            $script:sweepSubscriptions += , @($Subscriptions)
            foreach ($subscription in $Subscriptions) {
                [pscustomobject]@{
                    id = "sweep-$($subscription.id)"; type = 'AZSC/Subscription/SecurityPolicySweep'
                    subscriptionId = $subscription.id; properties = @{}
                }
            }
        }

        $result = Get-ScoutRawInventory -IncludeSubscriptionSecurityPolicy

        $script:sweepSubscriptions.Count | Should -Be 1
        $script:sweepSubscriptions[0][0].id | Should -Be 'sub-1'
        @($result.Resources | Where-Object type -eq 'AZSC/Subscription/SecurityPolicySweep').Count | Should -Be 1
    }

    It 'drops per-subscription Defender assessments of resources the sweep no longer returns' {
        $live = '/subscriptions/sub-1/resourceGroups/rg/providers/Microsoft.Compute/virtualMachines/vm-live'
        $deleted = '/subscriptions/sub-1/resourceGroups/rg/providers/Microsoft.Compute/virtualMachines/vm-deleted'
        function Search-AzGraph {
            param([string] $Query, [int] $First, [Parameter(ValueFromRemainingArguments)] $Rest)
            $null = $First, $Rest
            if ($Query -match '^resourcecontainers\b') { return @(New-MockSubscriptionRow -Id 'sub-1') }
            if ($Query -match '^resources\b') {
                return @([pscustomobject]@{ id = $live; name = 'vm-live'; type = 'microsoft.compute/virtualmachines'; subscriptionId = 'sub-1' })
            }
            return @()
        }
        function Get-ScoutSubscriptionSecurityPolicySweep {
            param([object[]] $Subscriptions)
            $null = $Subscriptions
            [pscustomobject]@{
                id = 'sweep-sub-1'; type = 'AZSC/Subscription/SecurityPolicySweep'; subscriptionId = 'sub-1'
                properties = [pscustomobject]@{
                    DefenderAssessments = @(
                        [pscustomobject]@{ Id = "$live/providers/Microsoft.Security/assessments/a"; ResourceDetails = [pscustomobject]@{ Id = $live } }
                        [pscustomobject]@{ Id = "$deleted/providers/Microsoft.Security/assessments/a"; ResourceDetails = [pscustomobject]@{ Id = $deleted } }
                    )
                }
            }
        }

        $result = Get-ScoutRawInventory -IncludeSubscriptionSecurityPolicy

        $sweep = @($result.Resources | Where-Object type -eq 'AZSC/Subscription/SecurityPolicySweep')[0]
        @($sweep.properties.DefenderAssessments).Count | Should -Be 1
        $sweep.properties.DefenderAssessments[0].ResourceDetails.Id | Should -Be $live
    }

    It 'maps each failed subscription sweep dataset only to its owning collector' -TestCases @(
        @{ Dataset = 'DefenderAlerts'; Collector = 'Security/DefenderAlerts' }
        @{ Dataset = 'DefenderAssessments'; Collector = 'Security/DefenderAssessments' }
        @{ Dataset = 'DefenderPricing'; Collector = 'Security/DefenderPricing' }
        @{ Dataset = 'DefenderSecureScores'; Collector = 'Security/DefenderSecureScore' }
        @{ Dataset = 'DefenderSecureScoreControls'; Collector = 'Security/DefenderSecureScore' }
        @{ Dataset = 'SubscriptionDiagnosticSettings'; Collector = 'Monitor/SubscriptionDiagnosticSettings' }
        @{ Dataset = 'PolicyComplianceStates'; Collector = 'Management/PolicyComplianceStates' }
    ) {
        param($Dataset, $Collector)
        function Get-ScoutSubscriptionSecurityPolicySweep {
            param([object[]] $Subscriptions)
            $statuses = [ordered]@{
                DefenderAlerts = 'Success'; DefenderAssessments = 'Success'; DefenderPricing = 'Success'
                DefenderSecureScores = 'Success'; DefenderSecureScoreControls = 'Skipped'
                SubscriptionDiagnosticSettings = 'Success'; PolicyComplianceStates = 'Success'
            }
            $statuses[$Dataset] = 'Unavailable'
            [pscustomobject]@{
                id = 'sweep-sub-1'; type = 'AZSC/Subscription/SecurityPolicySweep'
                subscriptionId = $Subscriptions[0].id; subscriptionName = $Subscriptions[0].name
                properties = [pscustomobject]@{
                    CollectionStatus = [pscustomobject]$statuses
                    CollectionErrors = @([pscustomobject]@{ Dataset = $Dataset; Message = "simulated $Dataset denial" })
                }
            }
        }

        $result = Get-ScoutRawInventory -IncludeSubscriptionSecurityPolicy
        $health = @($result.CollectionHealth | Where-Object Dataset -like "SecurityPolicy/$Dataset*")

        $health.Count | Should -Be 1
        $health[0].Status | Should -Be 'Unavailable'
        $health[0].Reason | Should -Be "simulated $Dataset denial"
        @($health[0].Collectors) | Should -Be @($Collector)
        @($result.CollectionHealth | Where-Object { $_.Collectors -contains 'Security/DefenderAlerts' -and $Dataset -ne 'DefenderAlerts' }).Count | Should -Be 0
    }

    It 'does not report dependent secure-score controls as failed when no secure score exists' {
        function Get-ScoutSubscriptionSecurityPolicySweep {
            param([object[]] $Subscriptions)
            [pscustomobject]@{
                id = 'sweep-sub-1'; type = 'AZSC/Subscription/SecurityPolicySweep'
                subscriptionId = $Subscriptions[0].id; subscriptionName = $Subscriptions[0].name
                properties = [pscustomobject]@{
                    CollectionStatus = [pscustomobject]@{
                        DefenderAlerts = 'Success'; DefenderAssessments = 'Success'; DefenderPricing = 'Success'
                        DefenderSecureScores = 'Success'; DefenderSecureScoreControls = 'Skipped'
                        SubscriptionDiagnosticSettings = 'Success'; PolicyComplianceStates = 'Success'
                    }
                    CollectionErrors = @()
                }
            }
        }

        $result = Get-ScoutRawInventory -IncludeSubscriptionSecurityPolicy

        @($result.CollectionHealth | Where-Object Dataset -like 'SecurityPolicy/DefenderSecureScoreControls*').Count | Should -Be 0
    }

    It 'reports a dataset Azure does not offer on the subscription as not assessed, with the stated reason' {
        function Get-ScoutSubscriptionSecurityPolicySweep {
            param([object[]] $Subscriptions)
            [pscustomobject]@{
                id = 'sweep-sub-1'; type = 'AZSC/Subscription/SecurityPolicySweep'
                subscriptionId = $Subscriptions[0].id; subscriptionName = $Subscriptions[0].name
                properties = [pscustomobject]@{
                    CollectionStatus = [pscustomobject]@{
                        DefenderAlerts = 'Success'; DefenderAssessments = 'Success'; DefenderPricing = 'Success'
                        DefenderSecureScores = 'Success'; DefenderSecureScoreControls = 'Success'
                        DefenderRegulatoryStandards = 'Unavailable'
                        SubscriptionDiagnosticSettings = 'Success'; PolicyComplianceStates = 'Success'
                    }
                    CollectionErrors = @()
                    CollectionReasons = [pscustomobject]@{ DefenderRegulatoryStandards = 'Not applicable: free tier.' }
                }
            }
        }

        $result = Get-ScoutRawInventory -IncludeSubscriptionSecurityPolicy
        $health = @($result.CollectionHealth | Where-Object Dataset -like 'SecurityPolicy/DefenderRegulatoryStandards*')

        $health.Count | Should -Be 1
        $health[0].Status | Should -Be 'NotAssessed'
        $health[0].Reason | Should -Be 'Not applicable: free tier.'
    }

    It 'feeds API results into tenant-wide envelopes without changing assessment-shaped rows' {
        $script:apiSubscriptions = @()
        function Get-ScoutApiResources {
                        [Diagnostics.CodeAnalysis.SuppressMessage('PSReviewUnusedParameter', '', Justification = 'Mock/shadow function must declare the full real-cmdlet signature so PowerShell parameter binding accepts every argument the code under test passes; not every parameter is exercised by this test.')]
            [Diagnostics.CodeAnalysis.SuppressMessage('PSUseSingularNouns', '', Justification = 'Name matches the real collector/API/fixture noun (often already plural in the product surface, e.g. ManagementGroups); renaming would break the shadow/mocked signature or the fixture-name convention used across this suite.')]
param([object[]] $Subscriptions, [string] $AzureEnvironment)
            $script:apiSubscriptions += , @($Subscriptions)
            [pscustomobject]@{ PolicyDefinitions = @([pscustomobject]@{ id = 'policy-1' }); PolicySetDefinitions = @() }
        }
        function ConvertTo-ScoutManagementGroupHierarchy {             [Diagnostics.CodeAnalysis.SuppressMessage('PSReviewUnusedParameter', '', Justification = 'Mock/shadow function must declare the full real-cmdlet signature so PowerShell parameter binding accepts every argument the code under test passes; not every parameter is exercised by this test.')]
param($Root) @() }
        function Get-ScoutTenantWideResource {
            param([object[]] $ApiResources)
            @(
                [pscustomobject]@{ type = 'AZSC/Management/RoleDefinition'; properties = @() }
                [pscustomobject]@{ type = 'AZSC/Management/PolicyDefinition'; properties = @($ApiResources[0].PolicyDefinitions) }
            )
        }

        # No switch: tenant-wide collection is unconditional (AB#6755). This test used to pass
        # `-IncludeTenantWideResources` explicitly, which is precisely why nothing noticed that
        # no production caller did -- proving the function HONOURS a switch says nothing about
        # whether anything sets it.
        $result = Get-ScoutRawInventory
        $shaped = ConvertFrom-ScoutInventory -Resources $result.Resources -ResourceContainers $result.ResourceContainers

        $script:apiSubscriptions.Count | Should -Be 1
        $script:apiSubscriptions[0][0].id | Should -Be 'sub-1'
        @($result.Resources | Where-Object type -eq 'AZSC/Management/RoleDefinition').Count | Should -Be 1
        @($result.Resources | Where-Object type -eq 'AZSC/Management/PolicyDefinition').Count | Should -Be 1
        @($shaped.virtualNetworks).Count | Should -Be 0
    }

    It 'records every per-subscription REST read as a source operation, so a failed read is not "none" (issue #104)' {
        function Get-ScoutApiResources {
            [Diagnostics.CodeAnalysis.SuppressMessage('PSReviewUnusedParameter', '', Justification = 'Mock/shadow function declares the real cmdlet signature for offline binding.')]
            [Diagnostics.CodeAnalysis.SuppressMessage('PSUseSingularNouns', '', Justification = 'Name matches the real collector/API noun.')]
            param([object[]] $Subscriptions, [string] $AzureEnvironment, [switch] $SkipPolicy, [switch] $DefinitionsOnly, [switch] $SkipManagedIdentities, [switch] $IncludeAdvisorScore)
            @(
                [pscustomobject]@{ Subscription = 'sub-1'; AdvisorScore = @([pscustomobject]@{ name = 'Cost' }); PolicyDefinitions = @(); PolicySetDefinitions = $null
                    FieldStatus = [pscustomobject]@{ AdvisorScore = 'Answered'; PolicyDefinitions = 'Answered'; PolicySetDefinitions = 'Failed' } }
            )
        }

        $result = Get-ScoutRawInventory
        $operations = @($result.SourceOperations | Where-Object { $_.PSObject.Properties['ParentId'] -and $_.ParentId -eq '/subscriptions/sub-1' })
        @($operations | Where-Object Dataset -eq 'AdvisorScore')[0].Status | Should -Be 'Success'
        @($operations | Where-Object Dataset -eq 'PolicyDefinitions')[0].Status | Should -Be 'Empty' -Because 'an answered empty list is an answer'
        $failed = @($operations | Where-Object Dataset -eq 'PolicySetDefinitions')[0]
        $failed.Status | Should -Be 'Failed' -Because 'a $null field with a Failed status is not a subscription that has none'

        # ... and the shaper turns those operations into the Complete flag the Advisor-score rule gates on
        $shaped = ConvertFrom-ScoutInventory -Resources $result.Resources -ResourceContainers $result.ResourceContainers -SourceOperations $result.SourceOperations
        $shaped['advisorScoresComplete'] | Should -BeTrue
        $shaped['policyDefinitionsComplete'] | Should -BeTrue
        $shaped['policySetDefinitionsComplete'] | Should -BeFalse
    }

    It 'turns a governance dataset read in part into a Partial collection-health row with counts (issue #104)' {
        function Get-ScoutGovernanceDataset {
            [Diagnostics.CodeAnalysis.SuppressMessage('PSReviewUnusedParameter', '', Justification = 'Mock/shadow function declares the real cmdlet signature for offline binding.')]
            param([object[]] $Subscriptions, [string] $ManagementGroupId)
            $null = $Subscriptions, $ManagementGroupId
            [pscustomobject]@{
                roleAssignments = @(); roleDefinitions = @(); policyAssignments = @(); budgets = @(); resourceLocks = @()
                budgetsAvailable = $false
                completeness = @(
                    [pscustomobject]@{ Label = 'Budgets'; Asked = 3; Answered = 2; Failed = 1; Available = $false; Reason = 'Budgets was read for 2 of 3 subscription(s); 1 did not answer (HTTP 403). Checks that need the whole set read Not assessed.' }
                    [pscustomobject]@{ Label = 'Resource locks'; Asked = 3; Answered = 3; Failed = 0; Available = $true; Reason = $null }
                )
            }
        }

        $result = Get-ScoutRawInventory
        $rows = @($result.CollectionHealth | Where-Object { $_.Status -eq 'Partial' })
        $rows.Count | Should -Be 1 -Because 'only the dataset that was read in part is a row'
        $rows[0].Dataset | Should -Be 'Budgets'
        ($rows[0].ScopesAsked, $rows[0].ScopesAnswered, $rows[0].ScopesFailed) | Should -Be @(3, 2, 1)
        @($rows[0].Collectors).Count | Should -Be 0 -Because 'a Partial governance row must not poison any collector'
    }

    It 'appends operational enrichment only when explicitly requested' {
        $script:operationalInputs = @()
        function Get-ScoutOperationalCollectorEnrichment {
            param([object[]] $Resources, [object[]] $Subscriptions)
            $script:operationalInputs += , [pscustomobject]@{ Resources = @($Resources); Subscriptions = @($Subscriptions) }
            [pscustomobject]@{ id = 'operational-vm'; type = 'AZSC/Operational/VirtualMachine'; properties = @{} }
        }

        $result = Get-ScoutRawInventory -IncludeOperationalCollectorEnrichment

        $script:operationalInputs.Count | Should -Be 1
        $script:operationalInputs[0].Resources.Count | Should -BeGreaterThan 0
        $script:operationalInputs[0].Subscriptions[0].id | Should -Be 'sub-1'
        @($result.Resources | Where-Object type -eq 'AZSC/Operational/VirtualMachine').Count | Should -Be 1
    }

    It 'merges operational per-dataset failures into collector health while retaining envelopes' {
        function Get-ScoutOperationalCollectorEnrichment {
            param([object[]] $Resources, [object[]] $Subscriptions, [System.Collections.IList] $CollectionHealth)
            $null = $Resources, $Subscriptions
            [void]$CollectionHealth.Add([pscustomobject]@{
                    Dataset = 'Operational/VirtualMachine.EstimatedCost'; Source = 'Operational enrichment'
                    SourceDataset = 'VirtualMachine.EstimatedCost'; Status = 'Unavailable'; Reason = 'simulated 429'
                    ResourceTypes = @('AZSC/Operational/VirtualMachine'); Collectors = @('Compute/VirtualMachine')
                })
            [pscustomobject]@{ id = 'operational-vm'; type = 'AZSC/Operational/VirtualMachine'; properties = @{} }
        }

        $result = Get-ScoutRawInventory -IncludeOperationalCollectorEnrichment

        @($result.Resources | Where-Object id -eq 'operational-vm').Count | Should -Be 1
        $health = @($result.CollectionHealth | Where-Object SourceDataset -eq 'VirtualMachine.EstimatedCost')
        $health.Count | Should -Be 1
        $health[0].Reason | Should -Be 'simulated 429'
        $health[0].Collectors | Should -Be @('Compute/VirtualMachine')
    }
}

Describe 'Get-ScoutRawInventory -- SkipToken paging' {
    It 'follows SkipToken across pages and stops when it is absent' {
        # Search-AzGraph really returns a collection that both enumerates as the row objects
        # AND carries a `.SkipToken` note property on the collection itself (see the
        # documented `$response = Search-AzGraph ...; ... -SkipToken $response.SkipToken`
        # pattern) -- Add-Member on an array instance reproduces that shape for the mock.
        $script:callNumber = 0
        function Search-AzGraph {
                        [Diagnostics.CodeAnalysis.SuppressMessage('PSReviewUnusedParameter', '', Justification = 'Mock/shadow function must declare the full real-cmdlet signature so PowerShell parameter binding accepts every argument the code under test passes; not every parameter is exercised by this test.')]
param([string] $Query, [int] $First, [string] $SkipToken, [string] $ManagementGroup, [string[]] $Subscription, [string] $ErrorAction)
            if ($Query -notmatch '^resources\b') { return @() }
            $script:callNumber++
            if ($script:callNumber -eq 1) {
                $page = @([pscustomobject]@{ id = 'r1' })
                Add-Member -InputObject $page -NotePropertyName SkipToken -NotePropertyValue 'page2' -Force
                return , $page
            }
            $page = @([pscustomobject]@{ id = 'r2' })
            Add-Member -InputObject $page -NotePropertyName SkipToken -NotePropertyValue $null -Force
            return , $page
        }
        $result = Get-ScoutRawInventory
        $script:callNumber | Should -Be 2
        @($result.Resources | Where-Object { $_.id -in @('r1', 'r2') }).Count | Should -Be 2
    }
}

Describe 'Get-ScoutRawInventory -- subscription batching' {
    It 'batches an explicit subscription list into groups of 1000' {
        $ids = 1..2500 | ForEach-Object { "sub-$_" }
        $script:batchSizes = @()
        function Search-AzGraph {
                        [Diagnostics.CodeAnalysis.SuppressMessage('PSReviewUnusedParameter', '', Justification = 'Mock/shadow function must declare the full real-cmdlet signature so PowerShell parameter binding accepts every argument the code under test passes; not every parameter is exercised by this test.')]
param([string] $Query, [int] $First, [string] $SkipToken, [string] $ManagementGroup, [string[]] $Subscription, [string] $ErrorAction)
            if ($Query -match '^resources\b') { $script:batchSizes += @($Subscription).Count }
            return @()
        }
        Get-ScoutRawInventory -SubscriptionIds $ids | Out-Null
        $script:batchSizes.Count | Should -Be 3
        $script:batchSizes | Should -Be @(1000, 1000, 500)
    }

    It 'derives the subscription list from resourcecontainers when none is supplied' {
        function Search-AzGraph {
                        [Diagnostics.CodeAnalysis.SuppressMessage('PSReviewUnusedParameter', '', Justification = 'Mock/shadow function must declare the full real-cmdlet signature so PowerShell parameter binding accepts every argument the code under test passes; not every parameter is exercised by this test.')]
param([string] $Query, [int] $First, [string] $SkipToken, [string] $ManagementGroup, [string[]] $Subscription, [string] $ErrorAction)
            if ($Query -match '^resourcecontainers\b') {
                return @((New-MockSubscriptionRow -Id 'aaa'), (New-MockSubscriptionRow -Id 'bbb'))
            }
            return @()
        }
        $result = Get-ScoutRawInventory
        $result.ResourceContainers.Count | Should -Be 2
    }

    It 'actually scopes the later tables to the derived subscription list' {
        # Regression guard: `@($SubscriptionIds)` on an unbound [string[]] parameter is
        # `@($null)`, whose .Count is 1 -- so the "no explicit list supplied" branch never
        # fired on the DEFAULT path and every table after resourcecontainers silently ran as
        # one un-batched tenant-wide call. The assertion above (container count only) passed
        # either way, which is exactly why this one checks the -Subscription argument.
        $script:resourceCallSubscriptions = @()
        function Search-AzGraph {
                        [Diagnostics.CodeAnalysis.SuppressMessage('PSReviewUnusedParameter', '', Justification = 'Mock/shadow function must declare the full real-cmdlet signature so PowerShell parameter binding accepts every argument the code under test passes; not every parameter is exercised by this test.')]
param([string] $Query, [int] $First, [string] $SkipToken, [string] $ManagementGroup, [string[]] $Subscription, [string] $ErrorAction)
            if ($Query -match '^resourcecontainers\b') {
                return @((New-MockSubscriptionRow -Id 'aaa'), (New-MockSubscriptionRow -Id 'bbb'))
            }
            if ($Query -match '^resources\b') { $script:resourceCallSubscriptions += , @($Subscription) }
            return @()
        }
        Get-ScoutRawInventory -WarningAction SilentlyContinue | Out-Null
        $script:resourceCallSubscriptions.Count | Should -Be 1
        @($script:resourceCallSubscriptions[0] | Sort-Object) | Should -Be @('aaa', 'bbb')
    }
}

Describe 'Get-ScoutRawInventory -- throttling and error resilience' {
    It 'halves an oversized ARG page and retries without losing the dataset' {
        $script:securityPageSizes = @()
        function Search-AzGraph {
            param([string] $Query, [int] $First, [Parameter(ValueFromRemainingArguments)] $Rest)
            $null = $Rest
            if ($Query -match "microsoft\.security/assessments") {
                $script:securityPageSizes += $First
                if ($script:securityPageSizes.Count -eq 1) {
                    throw 'ResponsePayloadTooLarge: response payload size exceeded 16777216 bytes'
                }
                return @([pscustomobject]@{ id = 'assessment-1'; properties = [pscustomobject]@{} })
            }
            return @()
        }

        $result = Get-ScoutRawInventory -IncludeSecurityCenter

        $script:securityPageSizes | Should -Be @(200, 100)
        @($result.Security).Count | Should -Be 1
    }

    It 'retries a throttled (429) response with backoff before succeeding' {
        $script:attempts = 0
        Mock Start-Sleep { }
        function Search-AzGraph {
                        [Diagnostics.CodeAnalysis.SuppressMessage('PSReviewUnusedParameter', '', Justification = 'Mock/shadow function must declare the full real-cmdlet signature so PowerShell parameter binding accepts every argument the code under test passes; not every parameter is exercised by this test.')]
param([string] $Query, [int] $First, [string] $SkipToken, [string] $ManagementGroup, [string[]] $Subscription, [string] $ErrorAction)
            if ($Query -match '^resources\b') {
                $script:attempts++
                if ($script:attempts -lt 2) { throw 'Status: 429 (Too Many Requests)' }
                return @([pscustomobject]@{ id = 'r1' })
            }
            return @()
        }
        $result = Get-ScoutRawInventory
        $script:attempts | Should -Be 2
        @($result.Resources) | Where-Object { $_.id -eq 'r1' } | Should -Not -BeNullOrEmpty
    }

    It 'warns and skips (without throwing) a non-throttling failure' {
        function Search-AzGraph {
                        [Diagnostics.CodeAnalysis.SuppressMessage('PSReviewUnusedParameter', '', Justification = 'Mock/shadow function must declare the full real-cmdlet signature so PowerShell parameter binding accepts every argument the code under test passes; not every parameter is exercised by this test.')]
param([string] $Query, [int] $First, [string] $SkipToken, [string] $ManagementGroup, [string[]] $Subscription, [string] $ErrorAction)
            if ($Query -match '^resources\b') { throw 'AuthorizationFailed: access denied' }
            return @()
        }
        $result = Get-ScoutRawInventory -WarningVariable w -WarningAction SilentlyContinue
        ($w -join "`n") | Should -Match 'AuthorizationFailed'
        $health = @($result.CollectionHealth | Where-Object Dataset -eq 'Resources')
        $health.Count | Should -Be 1
        $health[0].Status | Should -Be 'Unavailable'
        @($health[0].ResourceTypes) | Should -BeNullOrEmpty
        @($health[0].Collectors) | Should -Contain 'Compute/VirtualMachine'
        @($health[0].Collectors) | Should -Contain 'Storage/PartnerStorage'
        @($health[0].Collectors) | Should -Contain 'Storage/BlobContainers'
        @($health[0].Collectors) | Should -Not -Contain 'General/SupportTickets'
        @($health[0].Collectors) | Should -Not -Contain 'Management/AdvisorScore'
        @($health[0].Collectors) | Should -Not -Contain 'General/ReservationRecom'
        @($health[0].Collectors) | Should -Contain 'Identity/ManagedIds'
    }

    It 'records the exact selected types when a filtered resources query fails' {
        function Search-AzGraph {
            [Diagnostics.CodeAnalysis.SuppressMessage('PSReviewUnusedParameter', '', Justification = 'Mock/shadow function declares the real cmdlet signature for offline binding.')]
            param([string] $Query, [int] $First, [string] $SkipToken, [string] $ManagementGroup, [string[]] $Subscription, [string] $ErrorAction)
            if ($Query -match '^resources\b') { throw 'AuthorizationFailed: access denied' }
            return @()
        }

        $result = Get-ScoutRawInventory -ResourceTypes @(
            'microsoft.compute/virtualmachines'
            'microsoft.storage/storageaccounts'
        ) -WarningAction SilentlyContinue

        $health = @($result.CollectionHealth | Where-Object Dataset -eq 'Resources')
        $health.Count | Should -Be 1
        @($health[0].ResourceTypes | Sort-Object) | Should -Be @(
            'microsoft.compute/virtualmachines'
            'microsoft.storage/storageaccounts'
        )
        @($health[0].Collectors) | Should -Contain 'Storage/BlobContainers'
        @($health[0].Collectors) | Should -Not -Contain 'Storage/PartnerStorage'
    }

    It 'maps a failed <Dataset> source only to its real collector consumers' -ForEach @(
        @{
            Dataset = 'Subscriptions and Resource Groups'; FailurePattern = '^resourcecontainers\b'; InvokeArgs = @{}
            ExpectedCollectors = @('Management/AllSubscriptions'); ExcludedCollectors = @('Compute/VirtualMachine')
            ExpectedTypes = @('microsoft.resources/subscriptions', 'microsoft.resources/subscriptions/resourcegroups')
        }
        @{
            Dataset = 'Network Resources'; FailurePattern = '^networkresources\b'
            InvokeArgs = @{ ResourceTypes = @('microsoft.network/virtualnetworks') }
            ExpectedCollectors = @('Networking/VirtualNetwork', 'Networking/vNETPeering')
            ExcludedCollectors = @('Networking/PublicIP', 'Security/DdosProtectionPlans')
            ExpectedTypes = @('microsoft.network/virtualnetworks')
        }
        @{
            Dataset = 'SupportTickets'; FailurePattern = '^SupportResources\b'; InvokeArgs = @{ IncludeSupportResources = $true }
            ExpectedCollectors = @('General/SupportTickets'); ExcludedCollectors = @('Compute/VirtualMachine')
            ExpectedTypes = @('microsoft.support/supporttickets')
        }
        @{
            Dataset = 'Backup Items'; FailurePattern = '^recoveryservicesresources\b'; InvokeArgs = @{ IncludeBackupResources = $true }
            ExpectedCollectors = @('Compute/VMOperationalData', 'Hybrid/ArcServerOperationalData', 'Management/Backup')
            ExcludedCollectors = @('Compute/VirtualMachine', 'Hybrid/ARCServers')
            ExpectedTypes = @('microsoft.recoveryservices/vaults/backuppolicies', 'microsoft.recoveryservices/vaults/backupfabrics/protectioncontainers/protecteditems')
        }
        @{
            Dataset = 'Virtual Desktop'; FailurePattern = '^desktopvirtualizationresources\b'; InvokeArgs = @{ IncludeDesktopVirtualization = $true }
            ExpectedCollectors = @('Compute/AVD', 'Compute/AVDApplications', 'Compute/AVDAzureLocal')
            ExcludedCollectors = @('General/SupportTickets')
            ExpectedTypes = @('microsoft.desktopvirtualization/hostpools', 'AZSC/ARMChild/AVDApplications')
        }
        @{
            Dataset = 'Update Manager: Assessments'; FailurePattern = '^patchassessmentresources\b'; InvokeArgs = @{ IncludeUpdateManagerResources = $true }
            ExpectedCollectors = @('Compute/VMOperationalData', 'Hybrid/ArcServerOperationalData')
            ExcludedCollectors = @('Compute/VirtualMachine', 'Hybrid/ARCServers')
            ExpectedTypes = @('microsoft.compute/virtualmachines/patchassessmentresults')
        }
        @{
            Dataset = 'Update Manager: Installations'; FailurePattern = '^patchinstallationresources\b'; InvokeArgs = @{ IncludeUpdateManagerResources = $true }
            ExpectedCollectors = @(); ExcludedCollectors = @('Compute/VirtualMachine', 'Compute/VMOperationalData')
            ExpectedTypes = @('microsoft.compute/virtualmachines/patchinstallationresults')
        }
        @{
            Dataset = 'Advisories'; FailurePattern = '^advisorresources\b'; InvokeArgs = @{ IncludeAdvisories = $true }
            ExpectedCollectors = @('Compute/VMOperationalData', 'Hybrid/ArcServerOperationalData')
            ExcludedCollectors = @('Management/AdvisorScore', 'Compute/VirtualMachine')
            ExpectedTypes = @('microsoft.advisor/recommendations')
        }
        @{
            Dataset = 'Security Center'; FailurePattern = '^securityresources\b'; InvokeArgs = @{ IncludeSecurityCenter = $true }
            ExpectedCollectors = @(); ExcludedCollectors = @('Assess: Security', 'Security/Vault')
            ExpectedTypes = @('microsoft.security/assessments')
        }
        @{
            Dataset = 'Retirements'; FailurePattern = 'ServiceID\s*=\s*case'; InvokeArgs = @{ IncludeRetirements = $true }
            ExpectedCollectors = @('Compute/VirtualMachine', 'Storage/PartnerStorage')
            ExcludedCollectors = @('General/SupportTickets', 'Management/AdvisorScore')
            ExpectedTypes = @()
        }
    ) {
        param($Dataset, $FailurePattern, $InvokeArgs, $ExpectedCollectors, $ExcludedCollectors, $ExpectedTypes)

        $script:rawFailurePattern = $FailurePattern
        function Search-AzGraph {
            [Diagnostics.CodeAnalysis.SuppressMessage('PSReviewUnusedParameter', '', Justification = 'Mock/shadow function declares the real cmdlet signature for offline binding.')]
            param([string] $Query, [int] $First, [string] $SkipToken, [string] $ManagementGroup, [string[]] $Subscription, [string] $ErrorAction)
            if ($Query -match $script:rawFailurePattern) { throw 'AuthorizationFailed: source unavailable' }
            return @()
        }

        $result = Get-ScoutRawInventory @InvokeArgs -WarningAction SilentlyContinue
        $health = @($result.CollectionHealth | Where-Object Dataset -eq $Dataset)

        $health.Count | Should -Be 1
        foreach ($collector in @($ExpectedCollectors)) { @($health[0].Collectors) | Should -Contain $collector }
        foreach ($collector in @($ExcludedCollectors)) { @($health[0].Collectors) | Should -Not -Contain $collector }
        foreach ($type in @($ExpectedTypes)) { @($health[0].ResourceTypes) | Should -Contain $type }
    }

    It 'records unavailable retirement evidence when the file-backed query cannot be read' {
        function Search-AzGraph {
            [Diagnostics.CodeAnalysis.SuppressMessage('PSReviewUnusedParameter', '', Justification = 'Mock/shadow function declares the real cmdlet signature for offline binding.')]
            param([string] $Query, [int] $First, [string] $SkipToken, [string] $ManagementGroup, [string[]] $Subscription, [string] $ErrorAction)
            return @()
        }

        $missingPath = Join-Path $TestDrive 'missing-retirement-query.kql'
        $result = Get-ScoutRawInventory -IncludeRetirements -RetirementQueryPath $missingPath -WarningAction SilentlyContinue
        $health = @($result.CollectionHealth | Where-Object Dataset -eq 'Retirements')

        $health.Count | Should -Be 1
        $health[0].Status | Should -Be 'Unavailable'
        @($health[0].Collectors) | Should -Contain 'Compute/VirtualMachine'
        @($health[0].Collectors) | Should -Contain 'Storage/PartnerStorage'
    }

    It 'warns with a diagnostic hint when literally nothing came back' {
        function Search-AzGraph {             [Diagnostics.CodeAnalysis.SuppressMessage('PSReviewUnusedParameter', '', Justification = 'Mock/shadow function must declare the full real-cmdlet signature so PowerShell parameter binding accepts every argument the code under test passes; not every parameter is exercised by this test.')]
param([Parameter(ValueFromRemainingArguments)] $Rest) return @() }
        Get-ScoutRawInventory -WarningVariable warnings -WarningAction SilentlyContinue | Out-Null
        ($warnings -join "`n") | Should -Match 'zero resources'
    }
}

Describe 'Get-ScoutRawInventory -- Invoke-Collect -FromInventory interoperability' {
    # The whole point of AB#5639 is that src/collect owns ONE pass whose rows feed
    # everything. `Get-ScoutRawInventory`'s comment-based help claims its output is a
    # drop-in `-FromInventory` argument; nothing asserted that, so this pins the
    # contract end to end (both functions mocked off Azure, no live call).

    It 'produces a row set Invoke-Collect can shape without going back to Resource Graph' {
        function Search-AzGraph {
                        [Diagnostics.CodeAnalysis.SuppressMessage('PSReviewUnusedParameter', '', Justification = 'Mock/shadow function must declare the full real-cmdlet signature so PowerShell parameter binding accepts every argument the code under test passes; not every parameter is exercised by this test.')]
param([string] $Query, [int] $First, [string] $SkipToken, [string] $ManagementGroup, [string[]] $Subscription, [string] $ErrorAction)
            if ($Query -match '^resourcecontainers\b') {
                return @([pscustomobject]@{
                        id = '/subscriptions/aaa'; name = 'demo-sub'; type = 'microsoft.resources/subscriptions'
                        subscriptionId = 'aaa'; location = $null; resourceGroup = $null
                        properties = [pscustomobject]@{ state = 'Enabled' }; tags = $null
                    })
            }
            if ($Query -match '^resources\b') {
                return @([pscustomobject]@{
                        id = '/subscriptions/aaa/rg/x/vnet1'; name = 'vnet1'; type = 'microsoft.network/virtualnetworks'
                        subscriptionId = 'aaa'; resourceGroup = 'rg-net'; location = 'eastus'
                        kind = $null; sku = $null; plan = $null; identity = $null; zones = $null
                        extendedLocation = $null; managedBy = $null
                        properties = [pscustomobject]@{
                            enableDdosProtection   = $false
                            virtualNetworkPeerings = @([pscustomobject]@{ name = 'peer1' })
                            subnets                = @()
                        }
                    })
            }
            return @()
        }

        $raw = Get-ScoutRawInventory -WarningAction SilentlyContinue
        $collect = Invoke-Collect -FromInventory $raw -Categories 'Networking' -WarningAction SilentlyContinue

        @($collect.subscriptions).Count | Should -Be 1
        $collect.subscriptions[0].id | Should -Be 'aaa'
        $collect.subscriptions[0].name | Should -Be 'demo-sub'

        # The scalar the rules actually filter on has to survive the round trip, not just
        # the row count -- peeringCount is computed in KQL on the live path and in
        # PowerShell on this one, so it is the honest end-to-end check.
        @($collect.networking.virtualNetworks).Count | Should -Be 1
        $collect.networking.virtualNetworks[0].name | Should -Be 'vnet1'
        $collect.networking.virtualNetworks[0].peeringCount | Should -Be 1
        $collect.networking.virtualNetworks[0].ddosEnabled | Should -BeFalse
    }

    It 'stops assessment scoring instead of turning a failed core raw dataset into an empty estate' {
        $script:typedFallbackCalls = 0
        function Search-AzGraph {
            [Diagnostics.CodeAnalysis.SuppressMessage('PSReviewUnusedParameter', '', Justification = 'Mock/shadow function declares the real cmdlet signature for offline binding.')]
            param([string] $Query, [int] $First, [string] $SkipToken, [string] $ManagementGroup, [string[]] $Subscription, [string] $ErrorAction)
            $script:typedFallbackCalls++
            throw 'no typed query should run after a required raw-source failure'
        }
        $raw = [pscustomobject]@{
            Resources = @()
            ResourceContainers = @(New-MockSubscriptionRow -Id 'aaa')
            CollectionHealth = @([pscustomobject]@{
                    Dataset = 'Resources'; Status = 'Unavailable'; Reason = 'simulated failure'
                    ResourceTypes = @(); Collectors = @('Compute/VirtualMachine')
                })
        }

        {
            Invoke-Collect -FromInventory $raw -Categories 'Compute' -Scope ArmOnly -WarningAction SilentlyContinue
        } | Should -Throw '*assessment scoring stopped because required inventory datasets are unavailable*'
        $script:typedFallbackCalls | Should -Be 0
    }

    It 'fails closed when the entire default inventory pass fails instead of returning typed empty data' {
        $script:typedFallbackCalls = 0
        function Get-ScoutRawInventory { throw 'simulated systemic raw failure' }
        function Search-AzGraph {
            [Diagnostics.CodeAnalysis.SuppressMessage('PSReviewUnusedParameter', '', Justification = 'Mock/shadow function declares the real cmdlet signature for offline binding.')]
            param([string] $Query, [int] $First, [string] $SkipToken, [string] $ManagementGroup, [string[]] $Subscription, [string] $ErrorAction)
            $script:typedFallbackCalls++
            return @()
        }

        $caught = $null
        try {
            Invoke-Collect -Categories 'AI' -Scope ArmOnly -WarningAction SilentlyContinue | Out-Null
        }
        catch { $caught = $_ }

        $caught | Should -Not -BeNullOrEmpty
        $caught.Exception.Data['AzureScoutFailureKind'] | Should -Be 'AssessmentSourceUnavailable'
        $caught.Exception.Message | Should -Match 'required inventory pass failed'
        $script:typedFallbackCalls | Should -Be 0
    }

    It 'does not block an AI-only assessment when an unselected backup source is unavailable' {
        function Search-AzGraph {
            [Diagnostics.CodeAnalysis.SuppressMessage('PSReviewUnusedParameter', '', Justification = 'Mock/shadow function declares the real cmdlet signature for offline binding.')]
            param([string] $Query, [int] $First, [string] $SkipToken, [string] $ManagementGroup, [string[]] $Subscription, [string] $ErrorAction)
            return @()
        }
        $raw = [pscustomobject]@{
            Resources = @()
            ResourceContainers = @(New-MockSubscriptionRow -Id 'aaa')
            CollectionHealth = @([pscustomobject]@{
                    Dataset = 'Backup Items'; Status = 'Unavailable'; Reason = 'simulated failure'
                    ResourceTypes = @(); Collectors = @('Compute/VMOperationalData')
                })
        }

        {
            Invoke-Collect -FromInventory $raw -Categories 'AI' -Scope ArmOnly -WarningAction SilentlyContinue
        } | Should -Not -Throw
    }

    It 'blocks a Compute assessment when its backup evidence source is unavailable' {
        $raw = [pscustomobject]@{
            Resources = @()
            ResourceContainers = @(New-MockSubscriptionRow -Id 'aaa')
            CollectionHealth = @([pscustomobject]@{
                    Dataset = 'Backup Items'; Status = 'Unavailable'; Reason = 'simulated failure'
                    ResourceTypes = @(); Collectors = @('Compute/VMOperationalData')
                })
        }

        {
            Invoke-Collect -FromInventory $raw -Categories 'Compute' -Scope ArmOnly -WarningAction SilentlyContinue
        } | Should -Throw '*assessment scoring stopped because required inventory datasets are unavailable*'
    }

    It 'continues scoring and keeps the health record when one granular ARM-child source is unavailable' {
        $raw = [pscustomobject]@{
            Resources = @()
            ResourceContainers = @(New-MockSubscriptionRow -Id 'aaa')
            CollectionHealth = @([pscustomobject]@{
                    Dataset = 'Resources'; Source = 'ARM Child'; SourceDataset = 'MLComputes'
                    Status = 'Unavailable'; Reason = 'simulated ARM child denial'
                    ResourceTypes = @('AZSC/ARMChild/MLComputes'); Collectors = @('AI/MLComputes')
                })
        }

        $collect = Invoke-Collect -FromInventory $raw -Categories 'AI' -Scope ArmOnly -WarningAction SilentlyContinue

        @($collect._meta.collectionHealth).Count | Should -Be 1
    }

    It 'does not block Identity when explicit Resources health names only a Compute collector' {
        $raw = [pscustomobject]@{
            Resources = @()
            ResourceContainers = @(New-MockSubscriptionRow -Id 'aaa')
            CollectionHealth = @([pscustomobject]@{
                    Dataset = 'Resources'; Status = 'Unavailable'; Reason = 'simulated Compute-only failure'
                    ResourceTypes = @('microsoft.compute/virtualmachines'); Collectors = @('Compute/VirtualMachine')
                })
        }

        {
            Invoke-Collect -FromInventory $raw -Categories 'Identity' -Scope ArmOnly -WarningAction SilentlyContinue
        } | Should -Not -Throw
    }

    It 'conservatively blocks a legacy Resources health record without collector ownership' {
        $raw = [pscustomobject]@{
            Resources = @()
            ResourceContainers = @(New-MockSubscriptionRow -Id 'aaa')
            CollectionHealth = @([pscustomobject]@{
                    Dataset = 'Resources'; Status = 'Unavailable'; Reason = 'legacy source failure'
                    ResourceTypes = @('microsoft.compute/virtualmachines')
                })
        }

        {
            Invoke-Collect -FromInventory $raw -Categories 'Identity' -Scope ArmOnly -WarningAction SilentlyContinue
        } | Should -Throw '*assessment scoring stopped because required inventory datasets are unavailable*'
    }

    It 'keeps the failed-source evidence during offline inventory rendering without making calls' {
        $script:offlineCalls = 0
        function Search-AzGraph {
            [Diagnostics.CodeAnalysis.SuppressMessage('PSReviewUnusedParameter', '', Justification = 'Mock/shadow function declares the real cmdlet signature for offline binding.')]
            param([string] $Query, [int] $First, [string] $SkipToken, [string] $ManagementGroup, [string[]] $Subscription, [string] $ErrorAction)
            $script:offlineCalls++
            throw 'offline rendering must not query Azure'
        }
        $raw = [pscustomobject]@{
            Resources = @()
            ResourceContainers = @(New-MockSubscriptionRow -Id 'aaa')
            CollectionHealth = @([pscustomobject]@{
                    Dataset = 'Resources'; Status = 'Unavailable'; Reason = 'simulated raw failure'
                    ResourceTypes = @(); Collectors = @('Compute/VirtualMachine')
                })
        }

        $collect = Invoke-Collect -FromInventory $raw -OfflineFromInventory -Categories 'Compute' -Scope ArmOnly -WarningAction SilentlyContinue

        $script:offlineCalls | Should -Be 0
        @($collect._meta.collectionHealth).Count | Should -Be 1
        $collect._meta.collectionHealth[0].Dataset | Should -Be 'Resources'
    }
}

Describe 'Get-ScoutRawInventory -- management group scoping' {
    It 'passes -ManagementGroup on the tenant-wide call when no subscription list is known yet' {
        function Search-AzGraph {
                        [Diagnostics.CodeAnalysis.SuppressMessage('PSReviewUnusedParameter', '', Justification = 'Mock/shadow function must declare the full real-cmdlet signature so PowerShell parameter binding accepts every argument the code under test passes; not every parameter is exercised by this test.')]
param([string] $Query, [int] $First, [string] $SkipToken, [string] $ManagementGroup, [string[]] $Subscription, [string] $ErrorAction)
            if ($Query -match '^resourcecontainers\b') { $script:sawMg = $ManagementGroup }
            return @()
        }
        Get-ScoutRawInventory -ManagementGroupId 'contoso-root-mg' | Out-Null
        $script:sawMg | Should -Be 'contoso-root-mg'
    }
}

Describe 'Get-ScoutRawInventory -- discovery of everything deployed (AB#9300)' {
    It 'sweeps every discovery table, adds rows not already found, and never duplicates one' {
        $script:queries = [System.Collections.Generic.List[string]]::new()
        function Search-AzGraph {
            param([string] $Query, [Parameter(ValueFromRemainingArguments)] $Rest)
            $null = $Rest
            $script:queries.Add($Query)
            if ($Query -match '^resourcecontainers\b') { return @(New-MockSubscriptionRow -Id 's1') }
            if ($Query -match '^resources\b') { return @([pscustomobject]@{ id = '/subscriptions/s1/providers/Microsoft.Authorization/roleAssignments/shared'; name = 'shared'; type = 'microsoft.authorization/roleassignments'; subscriptionId = 's1' }) }
            if ($Query -match '^authorizationresources\b') {
                return @(
                    [pscustomobject]@{ id = '/subscriptions/s1/providers/Microsoft.Authorization/roleAssignments/shared'; name = 'shared'; type = 'microsoft.authorization/roleassignments'; subscriptionId = 's1' }
                    [pscustomobject]@{ id = '/subscriptions/s1/providers/Microsoft.Authorization/roleAssignments/only-here'; name = 'only-here'; type = 'microsoft.authorization/roleassignments'; subscriptionId = 's1' }
                )
            }
            if ($Query -match '^managedservicesresources\b') { return @([pscustomobject]@{ id = '/subscriptions/s1/providers/Microsoft.ManagedServices/registrationDefinitions/d1'; name = 'd1'; type = 'microsoft.managedservices/registrationdefinitions'; subscriptionId = 's1' }) }
            return @()
        }

        $result = Get-ScoutRawInventory -SkipApiResourceSweep -CollectAllResourceGraphTables $true -WarningAction SilentlyContinue

        # The raw pass removes helpers it loaded once it returns; read the table list here.
        . (Join-Path (Split-Path $PSScriptRoot -Parent) 'src/collect/Get-ScoutResourceGraphDiscoveryTable.ps1')
        foreach ($table in Get-ScoutResourceGraphDiscoveryTable) {
            @($script:queries | Where-Object { $_ -match "^$($table.Table)\b" }).Count | Should -BeGreaterThan 0 -Because $table.Table
        }
        @($script:queries | Where-Object { $_ -match '^policyresources\b' })[0] | Should -Match "policyType\) !in~ \('BuiltIn','Static'\)"
        @($result.Resources | Where-Object { $_.PSObject.Properties['id'] -and [string]$_.id -like '*roleAssignments/shared' }).Count | Should -Be 1
        @($result.Resources | Where-Object { $_.PSObject.Properties['id'] -and [string]$_.id -like '*roleAssignments/only-here' }).Count | Should -Be 1
        @($result.Resources | Where-Object type -eq 'microsoft.managedservices/registrationdefinitions').Count | Should -Be 1
        @($result.Resources | Where-Object type -eq 'microsoft.managedservices/registrationdefinitions')[0].AZSCSourceTable | Should -Be 'managedservicesresources'
        @($result.Resources | Where-Object { $_.PSObject.Properties['id'] -and [string]$_.id -like '*roleAssignments/shared' })[0].PSObject.Properties['AZSCSourceTable'] | Should -BeNullOrEmpty
    }

    It 'adds what only Resource Manager returned and records the cross-check health' {
        function Search-AzGraph {
            param([string] $Query, [Parameter(ValueFromRemainingArguments)] $Rest)
            $null = $Rest
            if ($Query -match '^resourcecontainers\b') { return @(New-MockSubscriptionRow -Id 's1') }
            return @()
        }
        function Get-ScoutArmResourceCrossCheck {
            param([string[]] $SubscriptionIds, $KnownIds, [Parameter(ValueFromRemainingArguments)] $Rest)
            $null = $KnownIds, $Rest
            $script:crossCheckSubscriptions = $SubscriptionIds
            [pscustomobject]@{
                Rows = @([pscustomobject]@{ id = '/subscriptions/s1/resourceGroups/rg/providers/Microsoft.New/widgets/w'; name = 'w'; type = 'microsoft.new/widgets'; subscriptionId = 's1'; properties = $null; AZSCSource = 'ArmResourceList' })
                Health = @([pscustomobject]@{ Dataset = 'Discovery: Azure Resource Manager resource list [s2]'; Status = 'Unavailable'; Reason = 'x'; ResourceTypes = @(); Collectors = @() })
                Operations = @()
                Listed = 1
                Subscriptions = 1
            }
        }

        $result = Get-ScoutRawInventory -SubscriptionIds @('s1') -SkipApiResourceSweep -CollectArmResourceCrossCheck $true -WarningAction SilentlyContinue

        $script:crossCheckSubscriptions | Should -Be @('s1')
        @($result.Resources | Where-Object type -eq 'microsoft.new/widgets').Count | Should -Be 1
        @($result.CollectionHealth | Where-Object Dataset -like 'Discovery: Azure Resource Manager*').Count | Should -Be 1
    }

    It 'does neither when the run asks for named resource types only' {
        $script:queries = [System.Collections.Generic.List[string]]::new()
        function Search-AzGraph {
            param([string] $Query, [Parameter(ValueFromRemainingArguments)] $Rest)
            $null = $Rest
            $script:queries.Add($Query)
            return @()
        }
        $script:crossCheckCalled = $false
        function Get-ScoutArmResourceCrossCheck { param([Parameter(ValueFromRemainingArguments)] $Rest) $null = $Rest; $script:crossCheckCalled = $true }

        $null = Get-ScoutRawInventory -ResourceTypes @('microsoft.compute/virtualmachines') -SkipApiResourceSweep -CollectAllResourceGraphTables $true -CollectArmResourceCrossCheck $true -WarningAction SilentlyContinue

        @($script:queries | Where-Object { $_ -match '^(authorizationresources|policyresources|managedservicesresources)\b' }).Count | Should -Be 0
        $script:crossCheckCalled | Should -BeFalse
    }
}

Describe 'Get-ScoutRawInventory -- ARG response payload too large recovery' {
    BeforeAll {
        # A Search-AzGraph stand-in whose response size is proportional to subscriptions x page
        # size: a call over $script:payloadLimit "rows" fails the way the service does, with the
        # error code only in the error details (the exception message is just the generic
        # BadRequest text). Rows are served from a fixed ordered set with SkipToken paging.
        function New-ScoutPayloadTooLargeError {
            $exception = [System.InvalidOperationException]::new("Operation returned an invalid status code 'BadRequest'")
            $record = [System.Management.Automation.ErrorRecord]::new($exception, 'BadRequest', [System.Management.Automation.ErrorCategory]::InvalidResult, $null)
            $record.ErrorDetails = [System.Management.Automation.ErrorDetails]::new('{"error":{"code":"BadRequest","details":[{"code":"ResponsePayloadTooLarge","message":"Response payload size is 22483625, and has exceeded the limit of 16777216."}]}}')
            return $record
        }
    }

    BeforeEach {
        $script:argCalls = [System.Collections.Generic.List[object]]::new()
        $script:payloadLimit = 100
        $script:rowsPerSubscription = 60
        $script:alwaysFailSubscription = $null
        $script:genericFailureSubscription = $null
        function Search-AzGraph {
            [Diagnostics.CodeAnalysis.SuppressMessage('PSReviewUnusedParameter', '', Justification = 'Mock/shadow function must declare the full real-cmdlet signature so PowerShell parameter binding accepts every argument the code under test passes; not every parameter is exercised by this test.')]
            param([string] $Query, [int] $First, [string] $SkipToken, [string] $ManagementGroup, [string[]] $Subscription, [string] $ErrorAction)
            if ($Query -notmatch '^resources\b') { return @() }
            $script:argCalls.Add([pscustomobject]@{ First = $First; Subscriptions = @($Subscription); SkipToken = $SkipToken })
            if ($script:genericFailureSubscription -and @($Subscription) -contains $script:genericFailureSubscription) {
                throw "Operation returned an invalid status code 'BadRequest'"
            }
            if (@($Subscription).Count * $First -gt $script:payloadLimit -or ($script:alwaysFailSubscription -and @($Subscription) -contains $script:alwaysFailSubscription)) {
                throw (New-ScoutPayloadTooLargeError)
            }
            $all = foreach ($sub in @($Subscription) | Sort-Object) {
                foreach ($n in 1..$script:rowsPerSubscription) { [pscustomobject]@{ id = ('/subscriptions/{0}/resources/r{1:D3}' -f $sub, $n); subscriptionId = $sub } }
            }
            $all = @($all | Sort-Object id)
            $skip = if ($SkipToken) { [int]$SkipToken } else { 0 }
            $page = @($all | Select-Object -Skip $skip -First $First)
            $next = if (($skip + $First) -lt $all.Count) { [string]($skip + $First) } else { $null }
            Add-Member -InputObject $page -NotePropertyName SkipToken -NotePropertyValue $next -Force
            return , $page
        }
    }

    It 'splits the subscription batch when the smallest page still exceeds the limit, with no duplicate or lost rows' {
        $subs = @('sub-a', 'sub-b', 'sub-c', 'sub-d')
        $result = Get-ScoutRawInventory -SubscriptionIds $subs -WarningAction SilentlyContinue

        $rows = @($result.Resources | Where-Object { $_.id -like '/subscriptions/sub-*' })
        $rows.Count | Should -Be (4 * 60)
        @($rows.id | Select-Object -Unique).Count | Should -Be $rows.Count -Because 'a restart or split must not duplicate rows'
        foreach ($sub in $subs) { @($rows | Where-Object subscriptionId -eq $sub).Count | Should -Be 60 }

        $calls = @($script:argCalls)
        $calls[0].Subscriptions.Count | Should -Be 4 -Because 'the first attempt is the whole batch at the full page size'
        $calls[0].First | Should -Be 1000
        @($calls | Where-Object { $_.Subscriptions.Count -eq 2 }).Count | Should -BeGreaterThan 0 -Because 'the batch was split in halves'
        @($calls | Where-Object { $_.SkipToken } | Where-Object { $_.Subscriptions.Count -gt 2 }).Count | Should -Be 0 -Because 'no SkipToken is reused after a failed attempt'
    }

    It 'recovers with a smaller page and never carries a SkipToken across a page-size change' {
        $script:payloadLimit = 70      # one subscription: page 62 passes, 125 and above fail
        $result = Get-ScoutRawInventory -SubscriptionIds @('sub-a') -WarningAction SilentlyContinue

        $rows = @($result.Resources | Where-Object { $_.id -like '/subscriptions/sub-*' })
        $rows.Count | Should -Be 60
        @($rows.id | Select-Object -Unique).Count | Should -Be 60
        @($script:argCalls | ForEach-Object First) | Should -Be @(1000, 500, 250, 125, 62)
        @($script:argCalls | Where-Object SkipToken).Count | Should -Be 0 -Because 'all 60 rows fit one 62-row page'
    }

    It 'reports a single subscription that still fails at the minimum page size, and keeps the others' {
        $script:alwaysFailSubscription = 'sub-bad'
        $result = Get-ScoutRawInventory -SubscriptionIds @('sub-a', 'sub-bad') -WarningAction SilentlyContinue

        $rows = @($result.Resources | Where-Object { $_.id -like '/subscriptions/sub-*' })
        @($rows | Where-Object subscriptionId -eq 'sub-a').Count | Should -Be 60
        @($rows | Where-Object subscriptionId -eq 'sub-bad').Count | Should -Be 0
        $health = @($result.CollectionHealth | Where-Object { $_.PSObject.Properties['Dataset'] -and $_.Dataset -eq 'Resources' })
        $health.Count | Should -Be 1
        $health[0].Status | Should -Be 'Unavailable'
        $health[0].Reason | Should -Match 'ResponsePayloadTooLarge'
        $last = @($script:argCalls)[-1]
        $last.Subscriptions | Should -Be @('sub-bad')
        $last.First | Should -Be 50 -Because 'the failing subscription was tried at the minimum page size before giving up'
    }

    It 'does not retry or split a BadRequest that is not a payload-size failure' {
        $script:genericFailureSubscription = 'sub-a'
        $result = Get-ScoutRawInventory -SubscriptionIds @('sub-a', 'sub-b') -WarningAction SilentlyContinue

        @($script:argCalls).Count | Should -Be 1
        @($result.CollectionHealth | Where-Object { $_.PSObject.Properties['Dataset'] -and $_.Dataset -eq 'Resources' }).Count | Should -Be 1
    }
}
