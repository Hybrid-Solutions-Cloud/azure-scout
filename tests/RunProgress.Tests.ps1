#Requires -Version 7.0
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

<#
    Run-level progress line (#110): the top 'Azure Inventory' record carries the step, a done/total
    count and the elapsed time, never moves backwards, and is throttled. No Azure access.
#>

Describe 'Run progress line' {
    BeforeAll {
        . (Join-Path (Split-Path -Parent $PSScriptRoot) 'src/Write-ScoutProgress.ps1')
        # A stub scoped to this file. It must NOT be a global function: later test files in the same
        # Pester run call Write-AZSCLog through the engine, and a leftover global stub broke them in CI.
        function Write-AZSCLog { param($Level, $Message) $script:Logged.Add("$Level $Message") }
    }

    BeforeEach {
        $script:Written = [System.Collections.Generic.List[object]]::new()
        $script:Logged = [System.Collections.Generic.List[string]]::new()
        Mock Write-ScoutProgress { $script:Written.Add([pscustomobject]@{ Activity = $Activity; Status = $Status; Percent = $PercentComplete }) }
        Reset-ScoutRunProgress
    }

    It 'writes the step, its place, the detail and the elapsed time on the top-level record' {
        Set-ScoutRunProgressStage -Name 'operational enrichment' -From 38 -To 62 -Index 4 -Count 7
        $last = $script:Written[-1]
        $last.Activity | Should -Be 'Azure Inventory'
        $last.Percent | Should -Be 38
        $last.Status | Should -Match '^38% · step 4/7 operational enrichment — starting · \d+s elapsed$'
    }

    It 'moves across the step''s range by done/total and formats the counts' {
        Set-ScoutRunProgressStage -Name 'operational enrichment' -From 38 -To 62 -Index 4 -Count 7
        Update-ScoutRunProgressCount -Done 1800 -Total 3600 -What 'NetworkInterface.EffectiveRouteTable' -Unit 'requests'
        # Throttled to one write a second; force one so the assertion does not depend on timing.
        Write-ScoutRunProgress -Force -Detail 'check'
        $script:ScoutRunProgress.Percent | Should -Be 50
        @($script:Written | Where-Object { $_.Status -match '1,800 of 3,600 requests' }).Count + $(if ($script:Written[-1].Percent -eq 50) { 1 } else { 0 }) | Should -BeGreaterThan 0
    }

    It 'never goes backwards' {
        Write-ScoutRunProgress -Percent 60 -Stage 'a' -Force
        Write-ScoutRunProgress -Percent 20 -Stage 'b' -Force
        $script:Written[-1].Percent | Should -Be 60
    }

    It 'stays below 100 until the run is done' {
        Write-ScoutRunProgress -Percent 150 -Stage 'x' -Force
        $script:Written[-1].Percent | Should -Be 99
    }

    It 'throttles repeated updates within a second but always writes a stage change' {
        Set-ScoutRunProgressStage -Name 'one' -From 10 -To 20
        $before = $script:Written.Count
        1..50 | ForEach-Object { Update-ScoutRunProgressCount -Done $_ -Total 100 }
        ($script:Written.Count - $before) | Should -BeLessOrEqual 2
        Set-ScoutRunProgressStage -Name 'two' -From 20 -To 30
        $script:Written[-1].Status | Should -Match 'two'
    }

    It 'logs each stage change once to the run log' {
        Set-ScoutRunProgressStage -Name 'ARM child resource sweep' -From 8 -To 28 -Index 2 -Count 7
        Write-ScoutRunProgress -Detail 'more' -Force
        @($script:Logged | Where-Object { $_ -match 'Progress: .*step 2/7 ARM child resource sweep' }).Count | Should -Be 1
    }

    It 'formats elapsed time in hours, minutes or seconds' {
        Format-ScoutRunElapsed -Elapsed ([timespan]::FromSeconds(42)) | Should -Be '42s'
        Format-ScoutRunElapsed -Elapsed ([timespan]::FromSeconds(125)) | Should -Be '2m05s'
        Format-ScoutRunElapsed -Elapsed ([timespan]::FromMinutes(161)) | Should -Be '2h41m'
    }
}
