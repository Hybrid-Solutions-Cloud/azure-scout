#Requires -Version 7.0
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

<#
    An operational dataset that was not read reaches the collectors as a marker object
    (__AZSCError for a failure, __AZSCStatus for NotAssessed / NotSupported / NotApplicable). A
    collector must show it as N/A, never as data: a denied Arc policy read used to report
    'Compliant', and a machine Update Manager had not assessed reported 0 pending patches (#110,
    found in review of PR #112). Runs the real declarative collectors on the committed fixtures.
#>

BeforeAll {
    $script:RepoRoot = Split-Path -Parent $PSScriptRoot
    . (Join-Path $script:RepoRoot 'src/pipeline/Get-ScoutCollectorDefinition.ps1')
    . (Join-Path $script:RepoRoot 'src/pipeline/Invoke-ScoutDeclarativeCollector.ps1')
    . (Join-Path $script:RepoRoot 'src/Get-AZSCSafeProperty.ps1')
    . (Join-Path $script:RepoRoot 'src/Get-AZTICollectedValue.ps1')
    . (Join-Path $script:RepoRoot 'src/Get-AZSCIdSegment.ps1')

    function Invoke-MarkedCollector {
        param([string]$Category, [string]$Name, [string]$EnvelopeType, [string]$Property, $Marker, [string]$MachineType)
        $fixture = Get-Content (Join-Path $script:RepoRoot "tests/fixtures/collector-equivalence/$Category.json") -Raw | ConvertFrom-Json
        # The fixture's envelopes carry no operational properties, so build one per machine with the
        # machine's own id -- the join the collector makes -- holding only the marker under test.
        $machines = @($fixture.collectors.$Name.resources | Where-Object { [string]$_.TYPE -notlike 'AZSC/*' })
        $envelopes = @(foreach ($machine in $machines | Where-Object { [string]$_.TYPE -like $MachineType }) {
                [pscustomobject]@{ id = $machine.id; TYPE = $EnvelopeType; properties = [pscustomobject]@{ $Property = $Marker } }
            })
        $resources = @($machines) + $envelopes
        $definition = Get-ScoutCollectorDefinition -Path (Join-Path $script:RepoRoot "manifests/collectors/$Category/$Name.psd1")
        @(Invoke-ScoutDeclarativeCollector -Definition $definition -Context @{
                ScriptRoot = $script:RepoRoot; Subscriptions = $fixture.subscriptions; InTag = $false
                Resources = $resources; Retirements = $fixture.retirements; Task = 'Processing'
                File = $null; SmaResources = $null; TableStyle = 'Light20'; Unsupported = $fixture.unsupported
                RunTime = [datetime]::Parse('2026-07-01T00:00:00Z').ToUniversalTime()
            })
    }
}

Describe 'Collectors show an unread operational dataset as N/A' {
    It 'does not report Arc policy compliance from a <Marker> marker' -ForEach @(
        @{ Marker = 'NotAssessed'; Value = [pscustomobject]@{ __AZSCStatus = 'NotAssessed'; Reason = 'denied' } }
        @{ Marker = 'error'; Value = [pscustomobject]@{ __AZSCError = 'boom' } }
    ) {
        $rows = Invoke-MarkedCollector -Category Hybrid -Name ARCServers -EnvelopeType 'AZSC/Operational/ARCServers' -Property PolicyCompliance -Marker $Value -MachineType 'microsoft.hybridcompute/machines'
        $rows.Count | Should -BeGreaterThan 0
        @($rows | Where-Object { $_.'Policy Compliance' -ne 'N/A' }).Count | Should -Be 0 -Because 'an unread policy dataset must never read Compliant'
    }

    It 'does not report zero pending patches for a machine Update Manager has not assessed' {
        $rows = Invoke-MarkedCollector -Category Compute -Name VMOperationalData -EnvelopeType 'AZSC/Operational/VMOperationalData' -Property PatchAssessment -Marker ([pscustomobject]@{ __AZSCStatus = 'NotAssessed' }) -MachineType 'microsoft.compute/virtualmachines'
        $rows.Count | Should -BeGreaterThan 0
        @($rows | Where-Object { $_.'Pending Critical Patches' -ne 'N/A' }).Count | Should -Be 0
    }
}
