#Requires -Version 7.0
#Requires -Modules Pester

<#
    Issue #104 -- completeness flags reported data as complete when part of it failed to read.

    THE PRODUCT RULE: a check must never Pass or Fail on data that was only partly read; it reads
    NotAssessed with the reason. 3.18.21 fixed that for Azure Advisor. This file is the collection
    half of the same rule for everything else, one Describe per mechanism:

      1. Governance        a `...Available` flag meant "some rows came back". It now means EVERY read
                           answered (an empty answer counts; a denied or failed one does not), with a
                           Reason that counts what did not.
      2. ARM child sweep   `<dataset>Measured` means "at least one GET answered". `<dataset>Complete`
                           means every parent's GET did, `<dataset>Reason` counts what did not, and
                           collection health carries parents asked / answered / failed.
      3. REST per-subscription reads  a failed GET and "this subscription has none" were both $null.
      4. Typed Resource Graph queries a failed query is recorded in `_meta.failedQueries`.
      5. Defender plans    one subscription's failed read made a plan list look like "no plan".

    The scoring half (what each rule does with these flags) is tests/Assessment.PartialData.Tests.ps1.
    Every Azure command is mocked; nothing here touches Azure and no tenant, subscription or resource
    name from a real estate appears in a fixture.
#>

BeforeAll {
    $env:AZURESCOUT_SKIP_UPDATE_CHECK = '1'
    $script:Root = Split-Path $PSScriptRoot -Parent

    . (Join-Path $script:Root 'tests/helpers/Search-AzGraph.TestDouble.ps1')
    . (Join-Path $script:Root 'src/collect/Get-ScoutGovernanceDataset.ps1')
    . (Join-Path $script:Root 'src/ingest/Import-Governance.ps1')
    . (Join-Path $script:Root 'src/collect/ConvertFrom-ScoutInventory.ps1')
    . (Join-Path $script:Root 'src/collect/Get-ScoutApiResources.ps1')

    # Always replace a shadow another test file may have left: Pester discovers the suite in one session.
    function Invoke-AzRestMethod {
        [Diagnostics.CodeAnalysis.SuppressMessage('PSReviewUnusedParameter', '', Justification = 'Mock/shadow function must declare the real-cmdlet signature so Pester can bind every argument the code under test passes.')]
        param([string] $Method, [string] $Path)
    }
    function Get-AzRoleEligibilitySchedule {
        [Diagnostics.CodeAnalysis.SuppressMessage('PSReviewUnusedParameter', '', Justification = 'Mock/shadow function must declare the real-cmdlet signature.')]
        [CmdletBinding()]
        [OutputType([System.Array])]
        param([string] $Scope)
        @()
    }
    function Get-AzRoleAssignmentSchedule {
        [Diagnostics.CodeAnalysis.SuppressMessage('PSReviewUnusedParameter', '', Justification = 'Mock/shadow function must declare the real-cmdlet signature.')]
        [CmdletBinding()]
        [OutputType([System.Array])]
        param([string] $Scope)
        @()
    }

    # Synthetic identifiers only. 'private' in the name is how the tests prove a reason never repeats one.
    $script:SubA = '00000000-0000-0000-0000-00000000000a'
    $script:SubB = '00000000-0000-0000-0000-00000000000b'
    $script:SubC = '00000000-0000-0000-0000-00000000000c'
    $script:Subscriptions = @(
        [pscustomobject]@{ id = $script:SubA; name = 'private-sub-alpha' }
        [pscustomobject]@{ id = $script:SubB; name = 'private-sub-beta' }
        [pscustomobject]@{ id = $script:SubC; name = 'private-sub-gamma' }
    )

    function New-GovArgResponse {
        [OutputType([pscustomobject])]
        param([object[]] $Rows = @())
        [pscustomobject]@{ Data = @($Rows); Count = @($Rows).Count; SkipToken = $null; IsReadOnly = $true }
    }

    # What each per-subscription REST read answers: 200 by default, a status code, or 'throw'.
    function Set-GovMock {
        param([hashtable] $RestOutcome = @{}, [switch] $PolicyQueryFails, [switch] $AuthorizationQueryFails, [switch] $TenantScopeFails)
        $script:TenantScopeFails = [bool]$TenantScopeFails
        $script:RestOutcome = $RestOutcome
        $script:PolicyQueryFails = [bool]$PolicyQueryFails
        $script:AuthorizationQueryFails = [bool]$AuthorizationQueryFails
        Mock Search-AzGraph {
            if ($UseTenantScope) {
                if ($script:TenantScopeFails -and $Query -match 'managementgroups') { throw 'simulated refusal of the tenant-level read' }
                if ($Query -match 'managementgroups') { return (New-GovArgResponse -Rows @([pscustomobject]@{ name = 'root'; id = '/x/root'; displayName = 'Root'; parent = '' })) }
                return (New-GovArgResponse -Rows @())
            }
            if ($Query -match 'authorizationresources') {
                if ($script:AuthorizationQueryFails) { throw 'simulated Resource Graph failure' }
                return (New-GovArgResponse -Rows @([pscustomobject]@{ name = 'ra1'; id = '/x/ra1'; type = 'microsoft.authorization/roleassignments'; properties = [pscustomobject]@{ principalType = 'User' } }))
            }
            if ($Query -match 'policyresources') {
                if ($script:PolicyQueryFails) { throw 'simulated Resource Graph failure' }
                return (New-GovArgResponse -Rows @([pscustomobject]@{ name = 'pa1'; id = '/x/pa1'; type = 'microsoft.authorization/policyassignments'; properties = [pscustomobject]@{ enforcementMode = 'Default' } }))
            }
            return (New-GovArgResponse -Rows @())
        }
        Mock Invoke-AzRestMethod {
            $subscription = ($Path -split '/')[2]
            $kind = if ($Path -match 'budgets') { 'budgets' } else { 'locks' }
            $outcome = if ($script:RestOutcome.ContainsKey("$kind|$subscription")) { $script:RestOutcome["$kind|$subscription"] } else { 200 }
            if ($outcome -eq 'throw') { throw 'simulated transport failure' }
            if ($outcome -eq 200) {
                $row = @{ name = "$kind-row"; id = "/subscriptions/$subscription/providers/x/$kind-row"; properties = @{ level = 'CanNotDelete' } }
                return [pscustomobject]@{ StatusCode = 200; Content = (@{ value = @($row) } | ConvertTo-Json -Depth 6) }
            }
            return [pscustomobject]@{ StatusCode = [int]$outcome; Content = '{"error":{"code":"AuthorizationFailed"}}' }
        }
    }

    # One source operation per GET, as Get-ScoutArmChildResource records them.
    function New-SweepOperation {
        [OutputType([pscustomobject])]
        param([string] $Dataset, [string] $Parent, [string] $Status = 'Success')
        [pscustomobject]@{ Dataset = $Dataset; ParentId = $Parent; Uri = "$Parent/x?api-version=1"; Status = $Status; Count = 0; Reason = $null }
    }
}

Describe 'Governance datasets: available means EVERY read answered' {

    It 'is true, with no reason, when every read answered -- an empty answer counts' {
        Set-GovMock
        $dataset = Get-ScoutGovernanceDataset -Subscriptions $script:Subscriptions -WarningAction SilentlyContinue
        foreach ($name in 'roleAssignments', 'policyAssignments', 'budgets', 'resourceLocks') {
            $dataset."${name}Available" | Should -BeTrue -Because "$name was read in full"
            $dataset."${name}Reason" | Should -BeNullOrEmpty
        }
        @($dataset.completeness).Count | Should -Be 4

        # an estate with no budget at all is still a complete answer
        Set-GovMock
        Mock Invoke-AzRestMethod { [pscustomobject]@{ StatusCode = 200; Content = '{"value":[]}' } }
        $empty = Get-ScoutGovernanceDataset -Subscriptions $script:Subscriptions -WarningAction SilentlyContinue
        @($empty.budgets).Count | Should -Be 0
        $empty.budgetsAvailable | Should -BeTrue -Because 'no budget anywhere is a real answer, not a missing one'
    }

    It 'is false when one subscription was denied, says how many, and keeps the rows that did come back' {
        Set-GovMock -RestOutcome @{ "budgets|$($script:SubB)" = 403 }
        $dataset = Get-ScoutGovernanceDataset -Subscriptions $script:Subscriptions -WarningAction SilentlyContinue

        @($dataset.budgets).Count | Should -Be 2 -Because 'the two subscriptions that answered still contribute their rows'
        $dataset.budgetsAvailable | Should -BeFalse -Because 'two of three is not the estate'
        $dataset.budgetsReason | Should -Match '2 of 3 subscription'
        $dataset.budgetsReason | Should -Match '1 did not answer'
        $dataset.budgetsReason | Should -Match 'HTTP 403'
        $dataset.resourceLocksAvailable | Should -BeTrue -Because 'the locks were read for every subscription'
        $record = @($dataset.completeness | Where-Object Label -eq 'Budgets')[0]
        $record.Asked | Should -Be 3
        $record.Answered | Should -Be 2
        $record.Failed | Should -Be 1
    }

    It 'counts a transport failure the same as a refusal' {
        Set-GovMock -RestOutcome @{ "locks|$($script:SubC)" = 'throw'; "locks|$($script:SubA)" = 429 }
        $dataset = Get-ScoutGovernanceDataset -Subscriptions $script:Subscriptions -WarningAction SilentlyContinue
        $dataset.resourceLocksAvailable | Should -BeFalse
        $dataset.resourceLocksReason | Should -Match '1 of 3 subscription'
        $dataset.resourceLocksReason | Should -Match '2 did not answer'
        $dataset.budgetsAvailable | Should -BeTrue
    }

    It 'is false for a failed Resource Graph query and leaves the other query alone' {
        Set-GovMock -PolicyQueryFails
        $dataset = Get-ScoutGovernanceDataset -Subscriptions $script:Subscriptions -WarningAction SilentlyContinue
        $dataset.policyAssignmentsAvailable | Should -BeFalse
        $dataset.policyAssignmentsReason | Should -Match 'Policy assignments'
        @($dataset.policyAssignments).Count | Should -Be 0
        $dataset.roleAssignmentsAvailable | Should -BeTrue

        Set-GovMock -AuthorizationQueryFails
        $dataset = Get-ScoutGovernanceDataset -Subscriptions $script:Subscriptions -WarningAction SilentlyContinue
        $dataset.roleAssignmentsAvailable | Should -BeFalse
        $dataset.policyAssignmentsAvailable | Should -BeTrue
    }

    It 'is false, not true, when there was no subscription to ask' {
        Set-GovMock
        $dataset = Get-ScoutGovernanceDataset -Subscriptions @() -WarningAction SilentlyContinue
        $dataset.budgetsAvailable | Should -BeFalse
        $dataset.budgetsReason | Should -Match 'No subscription'
        $dataset.resourceLocksAvailable | Should -BeFalse
    }

    It 'never names a subscription, only counts' {
        Set-GovMock -RestOutcome @{ "budgets|$($script:SubA)" = 403; "budgets|$($script:SubB)" = 'throw' }
        $dataset = Get-ScoutGovernanceDataset -Subscriptions $script:Subscriptions -WarningAction SilentlyContinue
        $text = @($dataset.budgetsReason, $dataset.resourceLocksReason, $dataset.policyAssignmentsReason, $dataset.roleAssignmentsReason) -join ' '
        $text | Should -Not -Match 'private-sub'
        $text | Should -Not -Match '00000000-0000-0000-0000'
    }
}

Describe 'Import-Governance keeps the collect pass verdict, and reaches the same one on its own' {

    It 'reuses the raw pass flags and reasons as they are, and re-reads nothing' {
        Set-GovMock
        $collect = [pscustomobject]@{
            subscriptions = $script:Subscriptions
            governance    = [pscustomobject]@{
                managementGroups = @(); governanceRead = $true
                policyAssignments = @([pscustomobject]@{ name = 'p' }); policyAssignmentsAvailable = $true; policyAssignmentsReason = $null
                roleAssignments = @(); roleAssignmentsAvailable = $true; roleAssignmentsReason = $null
                # rows came back, but one subscription did not answer: the verdict is the pass's, not "rows > 0"
                budgets = @([pscustomobject]@{ name = 'b' }); budgetsAvailable = $false; budgetsReason = 'Budgets was read for 2 of 3 subscription(s); 1 did not answer.'
                resourceLocks = @(); resourceLocksAvailable = $true; resourceLocksReason = $null
            }
        }
        $result = Import-Governance -Collect $collect -WarningAction SilentlyContinue

        $result.governance.budgetsAvailable | Should -BeFalse
        $result.governance.budgetsReason | Should -Match '2 of 3'
        $result.governance.policyAssignmentsAvailable | Should -BeTrue
        $result.governance.roleAssignmentsAvailable | Should -BeTrue -Because 'an EMPTY array the pass read in full is an answer'
        $result.governance.resourceLocksAvailable | Should -BeTrue
        $result.governance.governanceRead | Should -BeTrue
        Should -Invoke Invoke-AzRestMethod -Times 0 -Exactly
        Should -Invoke Search-AzGraph -ParameterFilter { $Query -match 'authorizationresources|policyresources' } -Times 0 -Exactly
    }

    It 'reads the datasets itself on the typed path and applies the same rule' {
        Set-GovMock -RestOutcome @{ "budgets|$($script:SubC)" = 403 }
        $collect = [pscustomobject]@{
            subscriptions = $script:Subscriptions
            governance    = [pscustomobject]@{ managementGroups = @(); policyAssignments = @(); roleAssignments = @(); budgets = @(); resourceLocks = @() }
        }
        $result = Import-Governance -Collect $collect -WarningAction SilentlyContinue

        $result.governance.governanceRead | Should -BeFalse
        $result.governance.policyAssignmentsAvailable | Should -BeTrue
        $result.governance.roleAssignmentsAvailable | Should -BeTrue
        $result.governance.resourceLocksAvailable | Should -BeTrue
        $result.governance.budgetsAvailable | Should -BeFalse
        $result.governance.budgetsReason | Should -Match '2 of 3 subscription'
        @($result.governance.budgets).Count | Should -Be 2
    }

    It 'management groups are available only when the tenant-level read answered; the default-scope floor is not an answer' {
        $collect = [pscustomobject]@{
            subscriptions = $script:Subscriptions
            governance    = [pscustomobject]@{ managementGroups = @(); policyAssignments = @(); roleAssignments = @(); budgets = @(); resourceLocks = @() }
        }
        Set-GovMock
        $answered = Import-Governance -Collect $collect -WarningAction SilentlyContinue
        $answered.governance.managementGroupsAvailable | Should -BeTrue
        @($answered.governance.managementGroups).Count | Should -Be 1

        Set-GovMock -TenantScopeFails
        $refused = Import-Governance -Collect $collect -WarningAction SilentlyContinue
        $refused.governance.managementGroupsAvailable | Should -BeFalse -Because 'the default scope cannot see management groups: zero rows there is not "none exist"'
        $refused.governance.managementGroupsReason | Should -Match 'Management groups was read for 0 of 1 query scope'
        @($refused.governance.managementGroups).Count | Should -Be 0
    }

    It 'the typed path writes the same Partial collection-health row the raw pass does' {
        Set-GovMock -RestOutcome @{ "budgets|$($script:SubC)" = 403 }
        $collect = [pscustomobject]@{
            _meta         = [pscustomobject]@{ collectionHealth = @() }
            subscriptions = $script:Subscriptions
            governance    = [pscustomobject]@{ managementGroups = @(); policyAssignments = @(); roleAssignments = @(); budgets = @(); resourceLocks = @() }
        }
        $result = Import-Governance -Collect $collect -WarningAction SilentlyContinue
        $row = @($result._meta.collectionHealth | Where-Object { $_.Status -eq 'Partial' })
        $row.Count | Should -Be 1
        $row[0].Dataset | Should -Be 'Budgets'
        ($row[0].ScopesAsked, $row[0].ScopesAnswered, $row[0].ScopesFailed) | Should -Be @(3, 2, 1)
    }

    It 'a typed-path read that failed outright says so instead of reporting "available"' {
        Set-GovMock -PolicyQueryFails
        $collect = [pscustomobject]@{
            subscriptions = $script:Subscriptions
            governance    = [pscustomobject]@{ managementGroups = @(); policyAssignments = @(); roleAssignments = @(); budgets = @(); resourceLocks = @() }
        }
        $result = Import-Governance -Collect $collect -WarningAction SilentlyContinue
        $result.governance.policyAssignmentsAvailable | Should -BeFalse
        $result.governance.policyAssignmentsReason | Should -Match 'did not answer'
    }
}

Describe 'ARM child sweep: Complete says every parent answered, Measured only that one did' {

    It 'reports Measured and Complete, with no reason, when every parent answered (an empty answer included)' {
        $ops = @(
            (New-SweepOperation -Dataset 'SqlDatabaseTde' -Parent '/subscriptions/s/dbs/a' -Status 'Success')
            (New-SweepOperation -Dataset 'SqlDatabaseTde' -Parent '/subscriptions/s/dbs/b' -Status 'Empty')
        )
        $shaped = ConvertFrom-ScoutInventory -Resources @() -ResourceContainers @() -SourceOperations $ops
        $shaped['sqlTdeMeasured'] | Should -BeTrue
        $shaped['sqlTdeComplete'] | Should -BeTrue
        $shaped['sqlTdeReason'] | Should -BeNullOrEmpty
    }

    It 'keeps Measured true but reports Complete false, with counts, when one parent failed' {
        $ops = @(
            (New-SweepOperation -Dataset 'SqlDatabaseTde' -Parent '/subscriptions/s/dbs/private-a' -Status 'Success')
            (New-SweepOperation -Dataset 'SqlDatabaseTde' -Parent '/subscriptions/s/dbs/private-b' -Status 'Failed')
            (New-SweepOperation -Dataset 'SqlDatabaseTde' -Parent '/subscriptions/s/dbs/private-c' -Status 'Empty')
        )
        $shaped = ConvertFrom-ScoutInventory -Resources @() -ResourceContainers @() -SourceOperations $ops
        $shaped['sqlTdeMeasured'] | Should -BeTrue -Because 'something was read'
        $shaped['sqlTdeComplete'] | Should -BeFalse -Because 'one parent of three did not answer'
        $shaped['sqlTdeReason'] | Should -Match 'SqlDatabaseTde was read for 2 of 3 parent'
        $shaped['sqlTdeReason'] | Should -Match '1 failed'
        $shaped['sqlTdeReason'] | Should -Not -Match 'private'
        $record = @($shaped['sweepCompleteness'] | Where-Object Dataset -eq 'SqlDatabaseTde')[0]
        ($record.Asked, $record.Answered, $record.Failed) | Should -Be @(3, 2, 1)
        $record.Complete | Should -BeFalse
    }

    It 'counts a provider that is not registered as unread, not as answered' {
        $ops = @(
            (New-SweepOperation -Dataset 'SqlServerFirewallRules' -Parent '/subscriptions/s/srv/a' -Status 'Success')
            (New-SweepOperation -Dataset 'SqlServerFirewallRules' -Parent '/subscriptions/s/srv/b' -Status 'NotApplicable')
        )
        $shaped = ConvertFrom-ScoutInventory -Resources @() -ResourceContainers @() -SourceOperations $ops
        $shaped['sqlFirewallRulesMeasured'] | Should -BeTrue
        $shaped['sqlFirewallRulesComplete'] | Should -BeFalse
        $shaped['sqlFirewallRulesReason'] | Should -Match '1 could not be read'
    }

    It 'leaves a parent deleted after discovery out of the counts entirely (#110)' {
        $ops = @(
            (New-SweepOperation -Dataset 'SqlDatabaseTde' -Parent '/subscriptions/s/dbs/a' -Status 'Success')
            (New-SweepOperation -Dataset 'SqlDatabaseTde' -Parent '/subscriptions/s/dbs/gone' -Status 'ParentDeleted')
        )
        $shaped = ConvertFrom-ScoutInventory -Resources @() -ResourceContainers @() -SourceOperations $ops
        $shaped['sqlTdeComplete'] | Should -BeTrue -Because 'a resource that no longer exists is not an unread one'
        $record = @($shaped['sweepCompleteness'] | Where-Object Dataset -eq 'SqlDatabaseTde')[0]
        ($record.Asked, $record.Answered, $record.Failed) | Should -Be @(1, 1, 0)
    }

    It 'diagnostic coverage neither counts nor misses a resource deleted after discovery (#110)' {
        $vault = { param($name) "/subscriptions/s/resourceGroups/rg/providers/microsoft.keyvault/vaults/$name" }
        $rows = @(
            [pscustomobject]@{ id = (& $vault 'kv1'); name = 'kv1'; type = 'microsoft.keyvault/vaults'; subscriptionId = 's'; resourceGroup = 'rg' }
            [pscustomobject]@{ id = (& $vault 'kv-gone'); name = 'kv-gone'; type = 'microsoft.keyvault/vaults'; subscriptionId = 's'; resourceGroup = 'rg' }
        )
        $uri = { param($id) "https://management.azure.com$id/providers/Microsoft.Insights/diagnosticSettings?api-version=2021-05-01-preview" }
        $ops = @(
            [pscustomobject]@{ Dataset = 'ResourceDiagnosticSettings'; Status = 'Success'; Count = 1; Uri = (& $uri (& $vault 'kv1')); ParentId = '' }
            [pscustomobject]@{ Dataset = 'ResourceDiagnosticSettings'; Status = 'ParentDeleted'; Count = 0; Uri = (& $uri (& $vault 'kv-gone')); ParentId = '' }
        )
        $shaped = ConvertFrom-ScoutInventory -Resources $rows -ResourceContainers @() -SourceOperations $ops
        $shaped['diagnosticCoverageComplete'] | Should -BeTrue
        @($shaped['diagnosticCoverage'] | Where-Object type -eq 'microsoft.keyvault/vaults')[0].total | Should -Be 1
    }

    It 'treats a parent with several pages as failed when one page failed' {
        $ops = @(
            (New-SweepOperation -Dataset 'StorageBlobServiceProperties' -Parent '/subscriptions/s/sa/a' -Status 'Success')
            (New-SweepOperation -Dataset 'StorageBlobServiceProperties' -Parent '/subscriptions/s/sa/a' -Status 'Failed')
        )
        $shaped = ConvertFrom-ScoutInventory -Resources @() -ResourceContainers @() -SourceOperations $ops
        $shaped['blobServicePropertiesComplete'] | Should -BeFalse
        @($shaped['sweepCompleteness'] | Where-Object Dataset -eq 'StorageBlobServiceProperties')[0].Asked | Should -Be 1 -Because 'two pages are one parent'
    }

    It 'is neither Measured nor Complete when no read was made at all' {
        $shaped = ConvertFrom-ScoutInventory -Resources @() -ResourceContainers @() -SourceOperations @()
        $shaped['sqlTdeMeasured'] | Should -BeFalse
        $shaped['sqlTdeComplete'] | Should -BeFalse
        $shaped['sqlTdeReason'] | Should -Match 'was not read in this run'
    }

    It 'a second-level dataset is only as complete as the list that names its children' {
        $ops = @(
            (New-SweepOperation -Dataset 'AvsClusters' -Parent '/subscriptions/s/pc/one' -Status 'Failed')
            (New-SweepOperation -Dataset 'AvsClusters' -Parent '/subscriptions/s/pc/two' -Status 'Success')
            (New-SweepOperation -Dataset 'AvsDatastores' -Parent '/subscriptions/s/pc/two' -Status 'Success')
        )
        $shaped = ConvertFrom-ScoutInventory -Resources @() -ResourceContainers @() -SourceOperations $ops
        $shaped['avsClustersComplete'] | Should -BeFalse
        $shaped['avsDatastoresMeasured'] | Should -BeTrue
        $shaped['avsDatastoresComplete'] | Should -BeFalse -Because 'private cloud one has no datastore read at all: its cluster list failed'
        $shaped['avsDatastoresReason'] | Should -Match 'list that names its children'
    }

    It 'gives every Measured flag the shaper emits a Complete and a Reason beside it' {
        $keys = @((ConvertFrom-ScoutInventory -Resources @() -ResourceContainers @()).Keys)
        $measured = @($keys | Where-Object { $_ -like '*Measured' })
        $measured.Count | Should -BeGreaterThan 40
        $missing = @(
            foreach ($key in $measured) {
                $stem = $key.Substring(0, $key.Length - 'Measured'.Length)
                if ($keys -notcontains "${stem}Complete") { "${stem}Complete" }
                if ($keys -notcontains "${stem}Reason") { "${stem}Reason" }
            }
        )
        $missing -join ', ' | Should -BeNullOrEmpty
    }

    It 'diagnostic coverage leaves an unread resource out of the figures and says which type is incomplete' {
        $vault = { param($name) "/subscriptions/s/resourceGroups/rg/providers/microsoft.keyvault/vaults/$name" }
        $account = { param($name) "/subscriptions/s/resourceGroups/rg/providers/microsoft.storage/storageaccounts/$name" }
        $rows = @(
            [pscustomobject]@{ id = (& $vault 'kv1'); name = 'kv1'; type = 'microsoft.keyvault/vaults'; subscriptionId = 's'; resourceGroup = 'rg' }
            [pscustomobject]@{ id = (& $vault 'kv2'); name = 'kv2'; type = 'microsoft.keyvault/vaults'; subscriptionId = 's'; resourceGroup = 'rg' }
            [pscustomobject]@{ id = (& $account 'sa1'); name = 'sa1'; type = 'microsoft.storage/storageaccounts'; subscriptionId = 's'; resourceGroup = 'rg' }
        )
        $uri = { param($id) "https://management.azure.com$id/providers/Microsoft.Insights/diagnosticSettings?api-version=2021-05-01-preview" }
        $ops = @(
            [pscustomobject]@{ Dataset = 'ResourceDiagnosticSettings'; Status = 'Success'; Count = 0; Uri = (& $uri (& $vault 'kv1')); ParentId = '' }
            [pscustomobject]@{ Dataset = 'ResourceDiagnosticSettings'; Status = 'Failed'; Count = 0; Uri = (& $uri (& $vault 'kv2')); ParentId = '' }
            [pscustomobject]@{ Dataset = 'ResourceDiagnosticSettings'; Status = 'Empty'; Count = 0; Uri = (& $uri (& $account 'sa1')); ParentId = '' }
        )
        $shaped = ConvertFrom-ScoutInventory -Resources $rows -ResourceContainers @() -SourceOperations $ops

        $shaped['diagnosticCoverageMeasured'] | Should -BeTrue
        $shaped['diagnosticCoverageComplete'] | Should -BeFalse
        $shaped['diagnosticCoverageReason'] | Should -Match '2 of 3 resource'
        $vaults = @($shaped['diagnosticCoverage'] | Where-Object type -eq 'microsoft.keyvault/vaults')[0]
        $vaults.total | Should -Be 1 -Because 'the unread vault is not "checked with no coverage"'
        $vaults.unread | Should -Be 1
        $vaults.complete | Should -BeFalse
        $storage = @($shaped['diagnosticCoverage'] | Where-Object type -eq 'microsoft.storage/storageaccounts')[0]
        $storage.complete | Should -BeTrue -Because 'every storage account answered; the vault failure is not its problem'
    }
}

Describe 'REST per-subscription reads record whether they answered' {

    BeforeAll {
        function Start-Sleep {
            [Diagnostics.CodeAnalysis.SuppressMessage('PSAvoidOverwritingBuiltInCmdlets', '', Justification = 'Intentional shadow: the real function paces its calls and a unit test must not wait.')]
            [Diagnostics.CodeAnalysis.SuppressMessage('PSReviewUnusedParameter', '', Justification = 'Shadow must accept whatever the code under test passes.')]
            param([Parameter(ValueFromRemainingArguments)] $Rest)
        }
        function Get-AzAccessToken {
            [Diagnostics.CodeAnalysis.SuppressMessage('PSReviewUnusedParameter', '', Justification = 'Shadow must accept whatever the code under test passes.')]
            param([Parameter(ValueFromRemainingArguments)] $Rest)
            $placeholder = [System.Security.SecureString]::new()
            foreach ($character in 'placeholder'.ToCharArray()) { $placeholder.AppendChar($character) }
            [pscustomobject]@{ Token = $placeholder }
        }
        $script:RestSubs = @([pscustomobject]@{ id = 'sub-1'; name = 'one' }, [pscustomobject]@{ id = 'sub-2'; name = 'two' })
    }

    It 'tells a failed Advisor-score read from a subscription that has no score' {
        function Invoke-RestMethod {
            [Diagnostics.CodeAnalysis.SuppressMessage('PSAvoidOverwritingBuiltInCmdlets', '', Justification = 'Intentional shadow of the ARM REST endpoint.')]
            [Diagnostics.CodeAnalysis.SuppressMessage('PSReviewUnusedParameter', '', Justification = 'Shadow declares the real parameters the code under test passes.')]
            param([string] $Uri, [hashtable] $Headers, [string] $Method, [string] $ErrorAction, [int] $TimeoutSec, [switch] $SkipHttpErrorCheck, [string] $StatusCodeVariable)
            if ($Uri -match 'advisorScore') {
                if ($Uri -match 'sub-1') { Set-Variable -Name $StatusCodeVariable -Value 404 -Scope 1; return [pscustomobject]@{ error = 'NotFound' } }
                throw 'AuthorizationFailed'
            }
            [pscustomobject]@{ value = @() }
        }
        $result = @(Get-ScoutApiResources -Subscriptions $script:RestSubs -SkipPolicy -WarningAction SilentlyContinue)
        $result[0].AdvisorScore | Should -BeNullOrEmpty
        $result[1].AdvisorScore | Should -BeNullOrEmpty -Because 'both are $null; only FieldStatus can tell them apart'
        $result[0].FieldStatus.AdvisorScore | Should -Be 'Answered' -Because 'a 404 on the score is an accepted empty answer'
        $result[1].FieldStatus.AdvisorScore | Should -Be 'Failed'
    }

    It 'says Answered for an empty list and records only the fields that were asked' {
        function Invoke-RestMethod {
            [Diagnostics.CodeAnalysis.SuppressMessage('PSAvoidOverwritingBuiltInCmdlets', '', Justification = 'Intentional shadow of the ARM REST endpoint.')]
            [Diagnostics.CodeAnalysis.SuppressMessage('PSReviewUnusedParameter', '', Justification = 'Shadow declares the real parameters the code under test passes.')]
            param([string] $Uri, [hashtable] $Headers, [string] $Method, [string] $ErrorAction, [int] $TimeoutSec)
            [pscustomobject]@{ value = @() }
        }
        $definitionsOnly = @(Get-ScoutApiResources -Subscriptions @($script:RestSubs[0]) -DefinitionsOnly)
        @($definitionsOnly[0].FieldStatus.PSObject.Properties.Name | Sort-Object) | Should -Be @('PolicyDefinitions', 'PolicySetDefinitions') -Because 'a -DefinitionsOnly sweep asks nothing else'
        $definitionsOnly[0].FieldStatus.PolicyDefinitions | Should -Be 'Answered'

        $withScore = @(Get-ScoutApiResources -Subscriptions @($script:RestSubs[0]) -DefinitionsOnly -IncludeAdvisorScore)
        @($withScore[0].FieldStatus.PSObject.Properties.Name) | Should -Contain 'AdvisorScore'
    }

    It 'a REST field that failed makes advisorScoresComplete false, one that answered does not' {
        $ops = @(
            [pscustomobject]@{ Dataset = 'AdvisorScore'; ParentId = '/subscriptions/sub-1'; Status = 'Empty'; Count = 0 }
            [pscustomobject]@{ Dataset = 'AdvisorScore'; ParentId = '/subscriptions/sub-2'; Status = 'Failed'; Count = 0 }
        )
        $shaped = ConvertFrom-ScoutInventory -Resources @() -ResourceContainers @() -SourceOperations $ops
        $shaped['advisorScoresComplete'] | Should -BeFalse
        $shaped['advisorScoresReason'] | Should -Match 'AdvisorScore was read for 1 of 2 parent'

        $shaped = ConvertFrom-ScoutInventory -Resources @() -ResourceContainers @() -SourceOperations @($ops[0], (New-SweepOperation -Dataset 'AdvisorScore' -Parent '/subscriptions/sub-2' -Status 'Success'))
        $shaped['advisorScoresComplete'] | Should -BeTrue
    }
}

Describe 'Invoke-Collect carries the completeness flags into collect.json and collection health' {

    BeforeAll {
        Import-Module (Join-Path $script:Root 'AzureScout.psd1') -Force -ErrorAction Stop
        $script:Module = Get-Module AzureScout | Where-Object { $_.ModuleBase -eq $script:Root } | Select-Object -First 1
        Import-Module powershell-yaml

        # Drives Invoke-Collect's own raw pass with a stand-in Get-ScoutRawInventory, so what is asserted is what
        # Invoke-Collect does with the answer. $Scenario decides what failed.
        $script:CollectWith = {
            param([hashtable] $Scenario)
            # every switch has a default so a mock reads $script:Scenario.X without a missing-key error under StrictMode
            $script:Scenario = @{ TdeFailed = $false; BudgetsPartial = $false; DefenderFailed = $false; PricingQueryFails = $false }
            foreach ($key in $Scenario.Keys) { $script:Scenario[$key] = $Scenario[$key] }
            Mock Get-ScoutRawInventory {
                $subscription = [pscustomobject]@{ id = '/subscriptions/00000000-0000-0000-0000-00000000000a'; name = 'private-sub-alpha'; type = 'microsoft.resources/subscriptions'; subscriptionId = '00000000-0000-0000-0000-00000000000a'; location = $null; resourceGroup = $null; kind = $null; sku = $null; plan = $null; identity = $null; zones = $null; extendedLocation = $null; managedBy = $null; tenantId = 'ten'; properties = [pscustomobject]@{ state = 'Enabled'; managementGroupAncestorsChain = @() }; tags = $null }
                $tde = if ($script:Scenario.TdeFailed) { 'Failed' } else { 'Success' }
                $operations = @(
                    [pscustomobject]@{ Dataset = 'SqlDatabaseTde'; ParentId = '/subscriptions/s/dbs/private-a'; Uri = '/subscriptions/s/dbs/private-a/x'; Status = 'Success'; Count = 0 }
                    [pscustomobject]@{ Dataset = 'SqlDatabaseTde'; ParentId = '/subscriptions/s/dbs/private-b'; Uri = '/subscriptions/s/dbs/private-b/x'; Status = $tde; Count = 0 }
                    [pscustomobject]@{ Dataset = 'SqlServerFirewallRules'; ParentId = '/subscriptions/s/srv/private-a'; Uri = '/subscriptions/s/srv/private-a/x'; Status = 'Success'; Count = 0 }
                    [pscustomobject]@{ Dataset = 'AdvisorScore'; ParentId = '/subscriptions/00000000-0000-0000-0000-00000000000a'; Status = 'Success'; Count = 1 }
                )
                $budgetsOk = -not $script:Scenario.BudgetsPartial
                $governance = [pscustomobject]@{
                    roleAssignments = @(); policyAssignments = @(); budgets = @(); resourceLocks = @(); roleDefinitions = @()
                    roleAssignmentsAvailable = $true; roleAssignmentsReason = $null
                    policyAssignmentsAvailable = $true; policyAssignmentsReason = $null
                    budgetsAvailable = $budgetsOk
                    budgetsReason = if ($budgetsOk) { $null } else { 'Budgets was read for 2 of 3 subscription(s); 1 did not answer (HTTP 403). Checks that need the whole set read Not assessed.' }
                    resourceLocksAvailable = $true; resourceLocksReason = $null
                    completeness = @(if (-not $budgetsOk) { [pscustomobject]@{ Label = 'Budgets'; Asked = 3; Answered = 2; Failed = 1; Available = $false; Reason = 'Budgets was read for 2 of 3 subscription(s); 1 did not answer (HTTP 403). Checks that need the whole set read Not assessed.' } })
                    pimEligibility = @(); pimEligibilityAvailable = $true; pimEligibilityReason = $null
                    roleAssignmentSchedules = @(); roleAssignmentSchedulesMeasured = $true; roleAssignmentSchedulesReason = $null; privilegedAccessMeasured = $true
                }
                [pscustomobject]@{
                    Resources = @(); ResourceContainers = @($subscription); Advisories = @(); Security = @(); Retirements = @(); ApiResources = @()
                    Governance = $governance; CollectionHealth = @(); SourceOperations = $operations
                }
            }
            Mock Get-AzSubscription { @() }
            Mock Get-ScoutDefenderPlanSweep {
                if ($script:Scenario.DefenderFailed -and $null -ne $Outcome) { $Outcome['Asked'] = 1; $Outcome['Failed'] = 1 }
                elseif ($null -ne $Outcome) { $Outcome['Asked'] = 1; $Outcome['Failed'] = 0 }
                @()
            }
            Mock Get-ScoutExternalIdentitiesPolicy { [pscustomobject]@{ Collected = $false } }
            Mock Get-ScoutConditionalAccessPosture { $null }
            function global:Search-AzGraph {
                param([Parameter(ValueFromRemainingArguments)] $Rest)
                $text = [string]($Rest -join ' ')
                if ($script:Scenario.PricingQueryFails -and $text -match 'microsoft\.security/pricings') { throw 'simulated Resource Graph failure' }
                @()
            }
            try { Invoke-Collect -TenantID 'tenant-x' -WarningAction SilentlyContinue }
            finally { Remove-Item function:global:Search-AzGraph -ErrorAction SilentlyContinue }
        }
    }

    It 'says Complete, with no partial row, when every read answered' {
        $collect = & $script:Module $script:CollectWith @{}
        $collect.domains.databases.sqlTdeMeasured | Should -BeTrue
        $collect.domains.databases.sqlTdeComplete | Should -BeTrue
        $collect.domains.databases.sqlTdeReason | Should -BeNullOrEmpty
        $collect.domains.databases.sqlFirewallRulesComplete | Should -BeTrue
        $collect.management.advisorScoresComplete | Should -BeTrue
        $collect.governance.budgetsAvailable | Should -BeTrue
        $collect.governance.governanceRead | Should -BeTrue
        @($collect._meta.collectionHealth | Where-Object Status -eq 'Partial').Count | Should -Be 0
        @($collect._meta.failedQueries).Count | Should -Be 0
    }

    It 'carries one denied parent as Complete = false and a Partial health row with the counts' {
        $collect = & $script:Module $script:CollectWith @{ TdeFailed = $true }
        $collect.domains.databases.sqlTdeMeasured | Should -BeTrue
        $collect.domains.databases.sqlTdeComplete | Should -BeFalse
        $collect.domains.databases.sqlTdeReason | Should -Match '1 of 2 parent'
        $collect.domains.databases.sqlFirewallRulesComplete | Should -BeTrue -Because 'an unrelated dataset is not held back'

        $row = @($collect._meta.collectionHealth | Where-Object { $_.Status -eq 'Partial' -and $_.Dataset -eq 'SqlDatabaseTde' })
        $row.Count | Should -Be 1
        ($row[0].ScopesAsked, $row[0].ScopesAnswered, $row[0].ScopesFailed) | Should -Be @(2, 1, 1)
        $row[0].Reason | Should -Not -Match 'private'
        # a Partial row must never block scoring of a saved collect (that is for Unavailable and Failed)
        @($collect._meta.collectionHealth | Where-Object { $_.Status -in 'Unavailable', 'Failed' }).Count | Should -Be 0
    }

    It 'carries the governance verdict, and a health row for a partly read governance dataset' {
        $collect = & $script:Module $script:CollectWith @{ BudgetsPartial = $true }
        $collect.governance.budgetsAvailable | Should -BeFalse
        $collect.governance.budgetsReason | Should -Match '2 of 3 subscription'
        $collect.governance.policyAssignmentsAvailable | Should -BeTrue
        $row = @($collect._meta.collectionHealth | Where-Object { $_.Status -eq 'Partial' -and $_.Dataset -eq 'Budgets' })
        $row.Count | Should -Be 1
        $row[0].ScopesFailed | Should -Be 1
    }

    It 'says Defender plans are incomplete when a subscription did not answer' {
        $collect = & $script:Module $script:CollectWith @{ DefenderFailed = $true }
        $collect.security.defenderPlansComplete | Should -BeFalse
        $collect.security.defenderPlansReason | Should -Match 'Defender plans'
        @($collect._meta.collectionHealth | Where-Object { $_.Status -eq 'Partial' -and $_.Dataset -eq 'Defender plans' }).Count | Should -Be 1

        $collect = & $script:Module $script:CollectWith @{}
        $collect.security.defenderPlansComplete | Should -BeTrue
    }

    It 'records a failed typed Resource Graph query with the dataset paths it feeds' {
        $collect = & $script:Module $script:CollectWith @{ PricingQueryFails = $true }
        $failed = @($collect._meta.failedQueries | Where-Object Key -eq 'sqlDefenderPricing')
        $failed.Count | Should -Be 1
        @($failed[0].Paths) | Should -Contain 'domains.databases.sqlDefenderPricing'
        $failed[0].Reason | Should -Match "'sqlDefenderPricing'"
        @($collect._meta.collectionHealth | Where-Object { $_.Status -eq 'Partial' -and $_.Dataset -eq 'sqlDefenderPricing' }).Count | Should -Be 1
    }

    It 'writes a Reason beside every Complete flag the rules gate on' {
        $collect = & $script:Module $script:CollectWith @{}
        $json = $collect | ConvertTo-Json -Depth 100 | ConvertFrom-Json -Depth 100
        $missing = [System.Collections.Generic.List[string]]::new()
        $walk = $null
        $walk = {
            param($node, [string] $path)
            if ($node -is [System.Management.Automation.PSCustomObject]) {
                $names = @($node.PSObject.Properties.Name)
                foreach ($name in $names) {
                    if ($name -like '*Complete' -and $node.$name -is [bool]) {
                        $stem = $name.Substring(0, $name.Length - 'Complete'.Length)
                        if ($names -notcontains "${stem}Reason") { $missing.Add("$path.$name") }
                    }
                    & $walk $node.$name "$path.$name"
                }
            }
        }
        foreach ($section in 'domains', 'management', 'hybrid', 'security', 'governance', 'opsPosture') {
            if ($json.PSObject.Properties[$section]) { & $walk $json.$section $section }
        }
        $missing -join ', ' | Should -BeNullOrEmpty
    }
}
