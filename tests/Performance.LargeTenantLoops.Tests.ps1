#Requires -Version 7.0
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

<#
    #122 -- large-tenant runs spent about an hour in local loops that made no Azure call. Each fix
    keeps its output identical; these tests pin that, plus the property that made each one slow.
#>

BeforeAll {
    $script:Root = Split-Path $PSScriptRoot -Parent
    . (Join-Path $script:Root 'src/collect/Get-ScoutRawInventory.ps1')
    . (Join-Path $script:Root 'src/collect/ConvertFrom-ScoutInventory.ps1')
    . (Join-Path $script:Root 'src/collect/Get-ScoutVmQuotas.ps1')
}

Describe 'Defender stale-assessment filter takes a prebuilt id index (#122)' {
    BeforeAll {
        $script:Resources = @(
            [pscustomobject]@{ id = '/subscriptions/s1/resourceGroups/rg/providers/Microsoft.Compute/virtualMachines/vm1' }
            [pscustomobject]@{ id = '/subscriptions/s1/resourceGroups/rg/providers/Microsoft.Storage/storageAccounts/sa1' }
        )
        function New-Assessment([string]$ResourceId) {
            [pscustomobject]@{
                id         = "$ResourceId/providers/Microsoft.Security/assessments/a1"
                properties = [pscustomobject]@{ resourceDetails = [pscustomobject]@{ id = $ResourceId } }
            }
        }
        $script:Assessments = @(
            New-Assessment '/subscriptions/s1/resourceGroups/rg/providers/Microsoft.Compute/virtualMachines/VM1'
            New-Assessment '/subscriptions/s1/resourceGroups/rg/providers/Microsoft.Compute/virtualMachines/deleted'
            New-Assessment '/subscriptions/s2/resourceGroups/rg/providers/Microsoft.Compute/virtualMachines/unswept'
            New-Assessment '/subscriptions/s1'
        )
    }

    It 'gives the same result from an index as from the resource list' {
        $index = New-ScoutResourceIdIndex -Resources $script:Resources
        $fromIndex = @(Remove-ScoutStaleSecurityAssessment -Assessments $script:Assessments -ResourceIndex $index)
        $fromList = @(Remove-ScoutStaleSecurityAssessment -Assessments $script:Assessments -Resources $script:Resources)
        $fromIndex.Count | Should -Be 3
        ($fromIndex.properties.resourceDetails.id -join '|') | Should -Be ($fromList.properties.resourceDetails.id -join '|')
        $fromIndex.properties.resourceDetails.id | Should -Not -Contain '/subscriptions/s1/resourceGroups/rg/providers/Microsoft.Compute/virtualMachines/deleted'
    }

    It 'builds the index once in the raw sweep, not once per subscription' {
        $source = Get-Content -Raw (Join-Path $script:Root 'src/collect/Get-ScoutRawInventory.ps1')
        $source | Should -Match '\$sweptIndex = if \(\$pruneStaleAssessments\) \{ New-ScoutResourceIdIndex'
        $source | Should -Match '-ResourceIndex \$sweptIndex'
    }
}

Describe 'Collector categories do not force a garbage collection each (#122)' {
    It 'drops the per-category Clear-AZSCMemory call' {
        $source = Get-Content -Raw (Join-Path $script:Root 'src/pipeline/Invoke-ScoutProcessing.ps1')
        $source | Should -Not -Match 'Clear-AZSCMemory \}'
        $source | Should -Match '\$Bucket = \$null'
    }
}

Describe 'Multi-type inventory selectors keep global row order without re-reading types (#122)' {
    BeforeAll {
        $script:Rows = @(
            [pscustomobject]@{ id = '/r/1'; name = 'p1'; type = 'Microsoft.Migrate/projects'; resourceGroup = 'rg'; subscriptionId = 's'; location = 'x'; properties = [pscustomobject]@{} }
            [pscustomobject]@{ id = '/r/2'; name = 's1'; type = 'microsoft.offazure/vmwaresites'; resourceGroup = 'rg'; subscriptionId = 's'; location = 'x'; properties = [pscustomobject]@{} }
            [pscustomobject]@{ id = '/r/3'; name = 'p2'; type = 'microsoft.migrate/migrateprojects'; resourceGroup = 'rg'; subscriptionId = 's'; location = 'x'; properties = [pscustomobject]@{} }
            [pscustomobject]@{ id = '/r/4'; name = 's2'; type = 'Microsoft.OffAzure/HyperVSites'; resourceGroup = 'rg'; subscriptionId = 's'; location = 'x'; properties = [pscustomobject]@{} }
            [pscustomobject]@{ id = '/r/5'; name = 'p3'; type = 'microsoft.migrate/projects'; resourceGroup = 'rg'; subscriptionId = 's'; location = 'x'; properties = [pscustomobject]@{} }
        )
        $script:Shaped = ConvertFrom-ScoutInventory -Resources $script:Rows -ResourceContainers @() -SourceOperations @()
    }

    It 'returns multi-type rows in their original order, case-insensitively' {
        @($script:Shaped['migrateProjects'] | ForEach-Object name) | Should -Be @('p1', 'p2', 'p3')
    }

    It 'returns prefix-matched rows in their original order' {
        @($script:Shaped['discoverySites'] | ForEach-Object name) | Should -Be @('s1', 's2')
    }

    It 'no longer scans every row through Get-ScoutProp for a type match' {
        $source = Get-Content -Raw (Join-Path $script:Root 'src/collect/ConvertFrom-ScoutInventory.ps1')
        $source | Should -Not -Match '\$rows \| Where-Object'
    }
}

Describe 'VM quota lookup groups resources by subscription in one pass (#122)' {
    BeforeAll {
        function Get-AzContext { [pscustomobject]@{ Subscription = [pscustomobject]@{ Id = 'orig' }; Tenant = [pscustomobject]@{ Id = 't' } } }
        function Set-AzContext { param($Subscription, $Tenant) [pscustomobject]@{ Subscription = [pscustomobject]@{ Id = $Subscription } } }
        function Get-AzVMUsage { param($Location) [pscustomobject]@{ CurrentValue = 1; Location = $Location } }
    }

    It 'queries each subscription only for the locations of its own VMs and scale sets' {
        $resources = @(
            [pscustomobject]@{ subscriptionId = 'S1'; type = 'Microsoft.Compute/virtualMachines'; location = 'eastus' }
            [pscustomobject]@{ subscriptionId = 's1'; type = 'microsoft.compute/virtualmachinescalesets'; location = 'westus' }
            [pscustomobject]@{ subscriptionId = 's1'; type = 'microsoft.storage/storageaccounts'; location = 'northeurope' }
            [pscustomobject]@{ subscriptionId = 's2'; type = 'microsoft.compute/virtualmachines'; location = 'eastus' }
            [pscustomobject]@{ type = 'microsoft.compute/virtualmachines'; location = 'nowhere' }
            $null
        )
        $subscriptions = @(
            [pscustomobject]@{ id = 's1'; name = 'One' }
            [pscustomobject]@{ id = 's2'; name = 'Two' }
            [pscustomobject]@{ id = 's3'; name = 'Three' }
        )
        $result = Get-ScoutVmQuotas -Subscriptions $subscriptions -Resources $resources
        $pairs = @($result.properties | ForEach-Object { '{0}/{1}' -f $_.SubId, $_.Location })
        ($pairs | Sort-Object) | Should -Be @('s1/eastus', 's1/westus', 's2/eastus')
    }
}
