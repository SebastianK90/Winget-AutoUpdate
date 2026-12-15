BeforeAll {
    $script:PoliciesScript = Join-Path $PSScriptRoot '../Sources/Winget-AutoUpdate/WAU-Policies.ps1'

    # Stand-ins for the Windows-only ScheduledTasks cmdlets, so they can be mocked on any OS.
    function Get-WAUConfig {}
    function Get-ScheduledTask { param($TaskPath, $TaskName) }
    function Set-ScheduledTask { param($TaskPath, $TaskName, $Trigger) }
    function New-ScheduledTaskTrigger { param([switch]$AtLogOn, [switch]$Daily, [switch]$Weekly, [switch]$Once, $At, $DaysInterval, $DaysOfWeek, $WeeksInterval, $RandomDelay) }
}

Describe 'WAU-Policies.ps1 task trigger update' {

    BeforeEach {
        $script:InstallDir = Join-Path $TestDrive ([Guid]::NewGuid())
        New-Item -ItemType Directory -Path $InstallDir -Force | Out-Null
        $script:LogFile = Join-Path $InstallDir 'logs/LatestAppliedSettings.txt'
        $config = [pscustomobject]@{
            InstallLocation      = $InstallDir
            WAU_UpdatesAtLogon   = 0
            WAU_UpdatesInterval  = 'Daily'
            WAU_UpdatesAtTime    = '06:00:00'
            WAU_UpdatesTimeDelay = '00:30'
        }
        Mock Get-ItemProperty { [pscustomobject]@{ WAU_UpdatesInterval = 'Daily' } }
        Mock Get-WAUConfig { $config }
        Mock New-ScheduledTaskTrigger { [pscustomobject]@{ Kind = 'trigger' } }
        Mock Set-ScheduledTask {}
    }

    It 'still updates the task by its fixed path when the lookup fails (#1215)' {
        Mock Get-ScheduledTask { throw 'The system cannot find the file specified. (0x80070002)' }

        & $PoliciesScript

        $LASTEXITCODE | Should -Be 0
        Should -Invoke Set-ScheduledTask -Times 1 -Exactly -ParameterFilter { $TaskPath -eq '\WAU\' -and $TaskName -eq 'Winget-AutoUpdate' }
        Get-Content $LogFile -Raw | Should -Match 'Latest applied settings'
    }

    It 'does not log settings as applied when the task update fails' {
        Mock Get-ScheduledTask { throw 'lookup failed' }
        Mock Set-ScheduledTask { throw 'update failed' }

        & $PoliciesScript

        $LASTEXITCODE | Should -Be 1
        $log = Get-Content $LogFile -Raw
        $log | Should -Match 'FAILED to update task'
        $log | Should -Not -Match 'Latest applied settings'
    }
}
