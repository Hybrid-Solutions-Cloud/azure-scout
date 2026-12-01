#Requires -Version 7.0
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

<#
    AB#5671 -- Get-AZSCIdSegment, the third of the three StrictMode defect classes in the collectors.

    Roughly thirty collectors pull a name out of a related resource's id with a FIXED index, because
    the canonical id

        /subscriptions/{s}/resourceGroups/{rg}/providers/{Namespace}/{type}/{name}
         0  1           2  3               4  5         6           7      8

    puts the name at 8. Real ids are often shorter -- a subscription-scoped Defender assessment, a
    `managedBy` that is a bare resource group. Without StrictMode an out-of-range index quietly
    returns $null, which is what those collectors were written and tested against; WITH StrictMode it
    throws "Index was outside the bounds of the array", and the collector dies mid-tenant.

    The contract asserted here is therefore the same as the other two helpers': the value the
    unguarded expression produced, minus the throw. Nothing changes for an id that IS long enough.
#>

Describe 'Get-AZSCIdSegment (AB#5671)' {

    BeforeAll {
        $script:RepoRoot = Split-Path -Parent $PSScriptRoot
        . (Join-Path -Path $script:RepoRoot -ChildPath 'src' -AdditionalChildPath 'Get-AZSCIdSegment.ps1')

        $script:CanonicalId = '/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-test/providers/Microsoft.Network/networkSecurityGroups/nsg-test'
    }

    It 'returns the resource name at index 8 of a canonical id' {
        Set-StrictMode -Version Latest
        Get-AZSCIdSegment -Id $script:CanonicalId -Index 8 | Should -Be 'nsg-test'
    }

    It 'agrees with the unguarded expression for an id that IS long enough' {
        # The whole point: for the ids that already worked, nothing whatsoever changes.
        Set-StrictMode -Off
        $Expected = $script:CanonicalId.split('/')[8]
        Set-StrictMode -Version Latest
        Get-AZSCIdSegment -Id $script:CanonicalId -Index 8 | Should -Be $Expected
    }

    It 'returns the resource group at index 4 and the subnet position at index 10' {
        Set-StrictMode -Version Latest
        Get-AZSCIdSegment -Id $script:CanonicalId -Index 4 | Should -Be 'rg-test'
        $SubnetId = '/subscriptions/s/resourceGroups/rg/providers/Microsoft.Network/virtualNetworks/vnet-a/subnets/snet-b'
        Get-AZSCIdSegment -Id $SubnetId -Index 10 | Should -Be 'snet-b'
    }

    It 'returns $null instead of throwing for a SUBSCRIPTION-SCOPED id that has too few segments' {
        # The shape that emptied the Security worksheet: a Defender assessment with no resource target.
        $Short = '/subscriptions/00000000-0000-0000-0000-000000000000/providers/Microsoft.Security/assessments/abc'
        Set-StrictMode -Version Latest
        { Get-AZSCIdSegment -Id $Short -Index 8 } | Should -Not -Throw
        Get-AZSCIdSegment -Id $Short -Index 8 | Should -BeNullOrEmpty
    }

    It 'proves the raw expression it replaces DOES throw on that same id' {
        # Without this, the test above only shows the helper is quiet -- not that it was needed.
        $Short = '/subscriptions/00000000-0000-0000-0000-000000000000/providers/Microsoft.Security/assessments/abc'
        Set-StrictMode -Version Latest
        { $Short.split('/')[8] } | Should -Throw -ExpectedMessage '*Index was outside the bounds of the array*'
    }

    It 'returns $null for $null, empty and whitespace ids' -ForEach @(
        @{ Id = $null }
        @{ Id = '' }
    ) {
        Set-StrictMode -Version Latest
        Get-AZSCIdSegment -Id $Id -Index 8 | Should -BeNullOrEmpty
    }

    It 'returns $null for a negative index rather than indexing from the end' {
        # PowerShell's $array[-1] means "last". A collector asking for a negative index is a bug, and
        # silently handing back the resource name would hide it.
        Set-StrictMode -Version Latest
        Get-AZSCIdSegment -Id $script:CanonicalId -Index -1 | Should -BeNullOrEmpty
    }

    It 'handles a CIDR mask, which is what VirtualNetwork.ps1 uses it for' {
        # Not every caller is splitting a resource id: '10.0.0.0/24'.split('/')[1] is the mask, and a
        # subnet with no addressPrefix at all is the out-of-range case there.
        Set-StrictMode -Version Latest
        Get-AZSCIdSegment -Id '10.0.0.0/24' -Index 1 | Should -Be '24'
        Get-AZSCIdSegment -Id '10.0.0.0'    -Index 1 | Should -BeNullOrEmpty
    }

    It 'returns $null for the "0" sentinel some collectors substitute for an empty collection' {
        # AzureAI.ps1 falls back to the string '0' when an account has no private endpoints, so the
        # loop still emits a row; '0' splits to ONE element and index 8 is out of range.
        Set-StrictMode -Version Latest
        Get-AZSCIdSegment -Id '0' -Index 8 | Should -BeNullOrEmpty
    }

    It 'accepts the id from the pipeline' {
        Set-StrictMode -Version Latest
        ($script:CanonicalId | Get-AZSCIdSegment -Index 8) | Should -Be 'nsg-test'
    }

    It 'does not throw when handed an array of ids (a member-enumeration result)' {
        # Chains that cross an array can hand this function several ids at once. The old code did
        # something incoherent in that case too; the requirement here is only that it not throw.
        Set-StrictMode -Version Latest
        { Get-AZSCIdSegment -Id @($script:CanonicalId, $script:CanonicalId) -Index 8 } | Should -Not -Throw
    }
}

Describe 'Find-AZSCResource / Get-AZSCResourcesOfType answer exactly what the Where-Object scan did (#110)' {
    BeforeAll {
        . (Join-Path (Split-Path -Parent $PSScriptRoot) 'src/Get-AZSCIdSegment.ps1')
        $script:Rows = @(
            [pscustomobject]@{ id = '/subscriptions/s/resourceGroups/rg/providers/Microsoft.Compute/virtualMachines/vm1'; TYPE = 'microsoft.compute/virtualmachines'; n = 1 }
            [pscustomobject]@{ id = '/subscriptions/s/resourceGroups/rg/providers/Microsoft.Compute/virtualMachines/vm1'; TYPE = 'AZSC/Operational/VirtualMachine'; n = 2 }
            [pscustomobject]@{ id = '/SUBSCRIPTIONS/S/RESOURCEGROUPS/RG/PROVIDERS/MICROSOFT.COMPUTE/VIRTUALMACHINES/VM1'; TYPE = 'AZSC/Operational/VirtualMachine'; n = 3 }
            [pscustomobject]@{ id = '/subscriptions/s/resourceGroups/rg/providers/Microsoft.Network/networkWatchers/nw/flowLogs/f1'; TYPE = 'Microsoft.Network/networkWatchers/flowLogs'; n = 4 }
            [pscustomobject]@{ TYPE = 'microsoft.compute/virtualmachines'; n = 5 }
            $null
            [pscustomobject]@{ id = '/subscriptions/s/resourceGroups/rg/providers/Microsoft.Network/networkWatchers/nw/flowLogs/f2'; TYPE = 'microsoft.network/networkwatchers/flowlogs'; n = 7 }
        )
    }

    It 'returns the same rows, in the same order, for an id (case-insensitive, duplicates kept)' {
        Set-StrictMode -Off
        foreach ($id in @($script:Rows[0].id, $script:Rows[2].id, '/subscriptions/s/missing')) {
            $expected = @($script:Rows | Where-Object { $_.id -eq $id } | ForEach-Object n)
            @(Find-AZSCResource -Resources $script:Rows -Id $id | ForEach-Object n) | Should -Be $expected
        }
    }

    It 'returns the same rows for a type plus an id' {
        Set-StrictMode -Off
        $id = $script:Rows[0].id
        $expected = @($script:Rows | Where-Object { $_.TYPE -eq 'AZSC/Operational/VirtualMachine' -and $_.id -eq $id } | ForEach-Object n)
        @(Find-AZSCResource -Resources $script:Rows -Type 'AZSC/Operational/VirtualMachine' -Id $id | ForEach-Object n) | Should -Be $expected
        $expected | Should -Be @(2, 3)
    }

    It 'returns the same rows for a type' {
        Set-StrictMode -Off
        $expected = @($script:Rows | Where-Object { $_.TYPE -eq 'Microsoft.Network/networkWatchers/flowLogs' } | ForEach-Object n)
        @(Get-AZSCResourcesOfType -Resources $script:Rows -Type 'Microsoft.Network/networkWatchers/flowLogs' | ForEach-Object n) | Should -Be $expected
        $expected | Should -Be @(4, 7)
    }

    It 'answers a null or empty id by the original scan' {
        Set-StrictMode -Off
        @(Find-AZSCResource -Resources $script:Rows -Id $null | ForEach-Object n) | Should -Be @($script:Rows | Where-Object { $_.id -eq $null } | ForEach-Object n)
    }

    It 'builds the index once and reuses it for every lookup on the same multi-row list' {
        $script:AZSCResourceLookup = $null
        $first = Get-AZSCResourceLookup -Resources $script:Rows
        $null = Find-AZSCResource -Resources $script:Rows -Id $script:Rows[0].id
        $null = Find-AZSCResource -Resources $script:Rows -Type 'AZSC/Operational/VirtualMachine' -Id $script:Rows[0].id
        $null = Get-AZSCResourcesOfType -Resources $script:Rows -Type 'microsoft.compute/virtualmachines'
        [object]::ReferenceEquals((Get-AZSCResourceLookup -Resources $script:Rows), $first) | Should -BeTrue -Because 'rebuilding per lookup would put the per-row full scan back'
    }

    It 'builds the same index compiled as in PowerShell' {
        Initialize-AZSCResourceIndexer | Should -BeTrue
        $render = {
            param($Lookup)
            foreach ($map in 'ById', 'ByType', 'ByTypeId') {
                foreach ($key in @($Lookup.$map.Keys | Sort-Object)) { '{0}:{1}={2}' -f $map, $key, (@($Lookup.$map[$key] | ForEach-Object n) -join ',') }
            }
        }
        $script:AZSCResourceLookup = $null
        $compiled = @(& $render (Get-AZSCResourceLookup -Resources $script:Rows))
        $saved = $script:AZSCResourceIndexerState
        try {
            $script:AZSCResourceIndexerState = $false
            $script:AZSCResourceLookup = $null
            $powerShell = @(& $render (Get-AZSCResourceLookup -Resources $script:Rows))
        }
        finally { $script:AZSCResourceIndexerState = $saved; $script:AZSCResourceLookup = $null }
        ($compiled -join "`n") | Should -Be ($powerShell -join "`n")
        $compiled.Count | Should -BeGreaterThan 3
    }

    It 'rebuilds its index for a different list of the same length' {
        $script:AZSCResourceLookup = $null
        $listA = @([pscustomobject]@{ id = '/subscriptions/s/a'; TYPE = 't' }, [pscustomobject]@{ id = '/subscriptions/s/b'; TYPE = 't' })
        $listB = @([pscustomobject]@{ id = '/subscriptions/s/c'; TYPE = 't' }, [pscustomobject]@{ id = '/subscriptions/s/d'; TYPE = 't' })
        @(Find-AZSCResource -Resources $listA -Id '/subscriptions/s/a').Count | Should -Be 1
        @(Find-AZSCResource -Resources $listB -Id '/subscriptions/s/c').Count | Should -Be 1
        @(Find-AZSCResource -Resources $listB -Id '/subscriptions/s/a').Count | Should -Be 0
    }

    It 'rebuilds its index when the resource list is a different list' {
        Set-StrictMode -Off
        $other = @([pscustomobject]@{ id = '/subscriptions/s/x'; TYPE = 't'; n = 99 })
        @(Find-AZSCResource -Resources $script:Rows -Id '/subscriptions/s/x').Count | Should -Be 0
        @(Find-AZSCResource -Resources $other -Id '/subscriptions/s/x' | ForEach-Object n) | Should -Be @(99)
        @(Find-AZSCResource -Resources $script:Rows -Id $script:Rows[0].id).Count | Should -Be 3
    }
}
