#Requires -Version 5.1
#Requires -RunAsAdministrator
#Requires -Modules ActiveDirectory, GroupPolicy

<#
.SYNOPSIS
    Lab 34: GPO precedence. Breaks, resets, and verifies the Group Policy setup for APP01.

.EXAMPLE
    C:\Lab\Invoke-Lab.ps1 -Action Break -Scenario 1
    C:\Lab\Invoke-Lab.ps1 -Action Verify
    C:\Lab\Invoke-Lab.ps1 -Action Reset
#>

param(
    [Parameter(Mandatory)]
    [ValidateSet('Reset', 'Break', 'Verify')]
    [string]$Action,

    [ValidateRange(1, 5)]
    [int]$Scenario
)

$ErrorActionPreference = 'Stop'
$expectedDomain = 'corp.example.test'
$computer = Get-CimInstance -ClassName Win32_ComputerSystem
if ($computer.Name -ne 'DC01' -or $computer.Domain -ne $expectedDomain -or $computer.DomainRole -ne 5) {
    throw 'Run this script on DC01, the lab domain controller.'
}
if ($Action -eq 'Break' -and -not $Scenario) {
    throw 'Choose a scenario: -Scenario 1 through 5.'
}

$domain = Get-ADDomain -Identity $expectedDomain
$domainDn = $domain.DistinguishedName
$root = "OU=Corp,$domainDn"
$servers = "OU=Servers,$root"
$workstations = "OU=Workstations,$root"
$staff = "OU=Users,$root"
$stateFile = 'C:\Lab\state.json'

$domainGpo = 'Corp Domain Baseline'
$serverGpo = 'Corp Server Baseline'
$legacyGpo = 'Server Banner (2019)'
$serverGroup = 'Lab Servers'
$systemKey = 'HKLM\Software\Microsoft\Windows\CurrentVersion\Policies\System'

$expected = @{
    Caption = 'Corp Server Notice'
    Text    = 'Authorized administrators only. Every session on this server is logged.'
}

$tickets = @{
    1 = @'
TICKET 1 - Wrong logon banner on APP01
From: Security team
APP01 shows the generic "Corp Notice" banner when you log on. Servers must show the
"Corp Server Notice" banner from the Corp Server Baseline GPO. Nobody changed that GPO.
Find out why the server banner loses, and fix it without changing what workstations get.
'@
    2 = @'
TICKET 2 - Audit finding: APP01 is missing the domain baseline
From: Compliance
The quarterly audit says APP01 doesn't hide the last signed-in user name. Every machine
in the domain gets that setting from Corp Domain Baseline. The server banner still works.
Find out why APP01 doesn't get the domain baseline, and fix it.
'@
    3 = @'
TICKET 3 - APP01 shows an old banner
From: Server team
After last night's change window, APP01 shows "Corp Notice (2019)" at logon, with text
that points to a mailbox we shut down years ago. Corp Server Baseline wasn't edited.
Find out where the old banner comes from, and fix it.
'@
    4 = @'
TICKET 4 - Rebuilt server doesn't get server policy
From: Server team
APP01 was rejoined to the domain during a rebuild. Now none of the server settings
apply: no server banner at logon. The GPOs and their links look untouched.
Find out why APP01 is ignoring server policy, and fix it.
'@
    5 = @'
TICKET 5 - Server Baseline stopped applying after a "cleanup"
From: Security team
An admin "tightened" who Corp Server Baseline applies to. Since then APP01 shows the
generic "Corp Notice" banner. The GPO is still linked to Servers and still enabled.
Find out why APP01 skips the GPO, and fix it so APP01 gets the server banner again.
'@
}

function Write-Pass([string]$Message) { Write-Host "PASS  $Message" -ForegroundColor Green }
function Write-Fail([string]$Message) { Write-Host "FAIL  $Message" -ForegroundColor Red }
function Write-Hint([string]$Message) { Write-Host "      $Message" -ForegroundColor Yellow }

function Get-App01 {
    Get-ADComputer -LDAPFilter '(sAMAccountName=APP01$)' -Properties MemberOf
}

function Initialize-OrganizationalUnit([string]$Name, [string]$Path) {
    $dn = "OU=$Name,$Path"
    if (-not (Get-ADOrganizationalUnit -LDAPFilter "(distinguishedName=$dn)" -SearchBase $Path -SearchScope OneLevel)) {
        New-ADOrganizationalUnit -Name $Name -Path $Path -ProtectedFromAccidentalDeletion $true
    }
}

function Initialize-Gpo([string]$Name, [string]$Comment) {
    $gpo = Get-GPO -All | Where-Object DisplayName -eq $Name
    if (-not $gpo) {
        $gpo = New-GPO -Name $Name -Comment $Comment
    }
    $gpo.GpoStatus = 'AllSettingsEnabled'
    $gpo
}

function Set-Banner([string]$GpoName, [string]$Caption, [string]$Text) {
    Set-GPRegistryValue -Name $GpoName -Key $systemKey -ValueName 'legalnoticecaption' `
        -Type String -Value $Caption | Out-Null
    Set-GPRegistryValue -Name $GpoName -Key $systemKey -ValueName 'legalnoticetext' `
        -Type String -Value $Text | Out-Null
}

function Set-Link([string]$GpoName, [string]$Target, [string]$Enforced = 'No', [int]$Order = 0) {
    $link = (Get-GPInheritance -Target $Target).GpoLinks | Where-Object DisplayName -eq $GpoName
    if (-not $link) {
        New-GPLink -Name $GpoName -Target $Target -LinkEnabled Yes | Out-Null
    }
    $parameters = @{ Name = $GpoName; Target = $Target; LinkEnabled = 'Yes'; Enforced = $Enforced }
    if ($Order -gt 0) { $parameters.Order = $Order }
    Set-GPLink @parameters | Out-Null
}

function Remove-Link([string]$GpoName, [string]$Target) {
    if ((Get-GPInheritance -Target $Target).GpoLinks | Where-Object DisplayName -eq $GpoName) {
        Remove-GPLink -Name $GpoName -Target $Target | Out-Null
    }
}

function Update-App01Policy {
    # Best effort: APP01 may be restarting. Its own refresh cycle catches up later.
    try {
        Invoke-Command -ComputerName APP01 -ScriptBlock {
            gpupdate.exe /target:computer /force /wait:120 | Out-Null
        }
        Write-Output 'APP01 refreshed its computer policy.'
    } catch {
        Write-Warning "APP01 didn't refresh its policy now ($($_.Exception.Message)). Run gpupdate /force on APP01."
    }
}

function Reset-Lab([switch]$SkipRefresh) {
    Initialize-OrganizationalUnit 'Corp' $domainDn
    Initialize-OrganizationalUnit 'Servers' $root
    Initialize-OrganizationalUnit 'Workstations' $root
    Initialize-OrganizationalUnit 'Users' $root

    if (-not (Get-ADGroup -LDAPFilter "(sAMAccountName=$serverGroup)")) {
        New-ADGroup -Name $serverGroup -SamAccountName $serverGroup -GroupScope Global `
            -GroupCategory Security -Path $root -Description 'Servers that receive Corp Server Baseline'
    }

    Initialize-Gpo $domainGpo 'Applies to every computer in the domain.' | Out-Null
    Set-Banner $domainGpo 'Corp Notice' 'This system belongs to Corp. Activity may be monitored.'
    Set-GPRegistryValue -Name $domainGpo -Key $systemKey -ValueName 'dontdisplaylastusername' `
        -Type DWord -Value 1 | Out-Null

    Initialize-Gpo $serverGpo 'Applies to computers in the Servers OU.' | Out-Null
    Set-Banner $serverGpo $expected.Caption $expected.Text

    $legacy = Get-GPO -All | Where-Object DisplayName -eq $legacyGpo
    if ($legacy) { Remove-GPO -Guid $legacy.Id | Out-Null }

    Set-Link $domainGpo $domainDn
    Remove-Link $serverGpo $domainDn
    Remove-Link $serverGpo $workstations
    Set-GPInheritance -Target $servers -IsBlocked No | Out-Null
    Set-GPInheritance -Target $root -IsBlocked No | Out-Null
    Set-Link $serverGpo $servers -Order 1

    Set-GPPermission -Name $serverGpo -TargetName 'Authenticated Users' -TargetType Group `
        -PermissionLevel GpoApply -Replace | Out-Null
    $filtered = Get-GPPermission -Name $serverGpo -All | Where-Object { $_.Trustee.Name -eq $serverGroup }
    if ($filtered) {
        Set-GPPermission -Name $serverGpo -TargetName $serverGroup -TargetType Group `
            -PermissionLevel None -Replace | Out-Null
    }

    $app01 = Get-App01
    if (-not $app01) { throw 'APP01 has no computer account. Check the join-domain Run Command.' }
    if ($app01.MemberOf -contains (Get-ADGroup $serverGroup).DistinguishedName) {
        Remove-ADGroupMember -Identity $serverGroup -Members $app01 -Confirm:$false
    }
    if ($app01.DistinguishedName -ne "CN=APP01,$servers") {
        Move-ADObject -Identity $app01.DistinguishedName -TargetPath $servers
    }

    Set-Content -Path $stateFile -Value (@{ Scenario = 0 } | ConvertTo-Json)
    if (-not $SkipRefresh) { Update-App01Policy }
    Write-Output 'Reset complete. Group Policy for APP01 is back to the healthy state.'
}

function Invoke-Break([int]$Number) {
    Reset-Lab -SkipRefresh | Out-Null

    switch ($Number) {
        1 { Set-GPLink -Name $domainGpo -Target $domainDn -Enforced Yes | Out-Null }
        2 { Set-GPInheritance -Target $servers -IsBlocked Yes | Out-Null }
        3 {
            Initialize-Gpo $legacyGpo 'Old server banner. Do not use.' | Out-Null
            Set-Banner $legacyGpo 'Corp Notice (2019)' 'Questions? Email itsupport-legacy@corp.example.test.'
            Set-Link $legacyGpo $servers -Order 1
        }
        4 {
            $app01 = Get-App01
            Move-ADObject -Identity $app01.DistinguishedName -TargetPath $domain.ComputersContainer
        }
        5 {
            Set-GPPermission -Name $serverGpo -TargetName $serverGroup -TargetType Group `
                -PermissionLevel GpoApply -Replace | Out-Null
            Set-GPPermission -Name $serverGpo -TargetName 'Authenticated Users' -TargetType Group `
                -PermissionLevel GpoRead -Replace | Out-Null
        }
    }

    Set-Content -Path $stateFile -Value (@{ Scenario = $Number } | ConvertTo-Json)
    Update-App01Policy
    Write-Output ''
    Write-Output $tickets[$Number]
    Write-Output ''
    Write-Output 'Investigate from APP01 and DC01. When you think it''s fixed, run:'
    Write-Output '  C:\Lab\Invoke-Lab.ps1 -Action Verify'
}

function Get-App01State {
    Invoke-Command -ComputerName APP01 -ScriptBlock {
        $result = gpupdate.exe /target:computer /force /wait:120
        $system = Get-ItemProperty 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Policies\System'
        $listKey = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Group Policy\State\Machine\GPO-List'
        $applied = Get-ChildItem $listKey -ErrorAction SilentlyContinue |
            Sort-Object { [int]$_.PSChildName } |
            ForEach-Object { (Get-ItemProperty $_.PSPath).DisplayName }
        [pscustomobject]@{
            Caption      = $system.legalnoticecaption
            Text         = $system.legalnoticetext
            HideLastUser = $system.dontdisplaylastusername
            Applied      = @($applied)
            Gpupdate     = ($result -join ' ')
        }
    }
}

function Test-Lab {
    $scenario = 0
    if (Test-Path $stateFile) { $scenario = (Get-Content $stateFile -Raw | ConvertFrom-Json).Scenario }
    if ($scenario) { Write-Output "Checking scenario $scenario." }

    $failed = 0
    $app01 = Get-App01

    if ($app01.DistinguishedName -eq "CN=APP01,$servers") {
        Write-Pass 'APP01 is in the Servers OU.'
    } else {
        Write-Fail "APP01 is at $($app01.DistinguishedName)."
        Write-Hint 'Which GPOs can reach a computer depends on where its account sits in AD.'
        $failed++
    }

    $domainLink = (Get-GPInheritance -Target $domainDn).GpoLinks | Where-Object DisplayName -eq $domainGpo
    if ($domainLink -and $domainLink.Enabled) {
        Write-Pass "$domainGpo is still linked to the domain."
    } else {
        Write-Fail "$domainGpo must stay linked and enabled on the domain. Every computer needs it."
        $failed++
    }

    $domainCaption = (Get-GPRegistryValue -Name $domainGpo -Key $systemKey -ValueName 'legalnoticecaption' `
        -ErrorAction SilentlyContinue).Value
    $domainHide = (Get-GPRegistryValue -Name $domainGpo -Key $systemKey -ValueName 'dontdisplaylastusername' `
        -ErrorAction SilentlyContinue).Value
    if ($domainCaption -eq 'Corp Notice' -and $domainHide -eq 1) {
        Write-Pass "$domainGpo still has its original settings."
    } else {
        Write-Fail "$domainGpo was edited. Workstations rely on its banner and dontdisplaylastusername settings."
        Write-Hint 'Run -Action Reset to restore it, then -Action Break for your scenario to start over.'
        $failed++
    }

    $workstationGpos = (Get-GPInheritance -Target $workstations).InheritedGpoLinks.DisplayName
    if (($workstationGpos -contains $domainGpo) -and ($workstationGpos -notcontains $serverGpo)) {
        Write-Pass 'Workstations still get the domain baseline and not the server baseline.'
    } else {
        Write-Fail 'The fix changed what workstations receive.'
        Write-Hint "Workstations must get $domainGpo and must not get $serverGpo. Fix the cause on the server side."
        $failed++
    }

    try {
        $state = Get-App01State
    } catch {
        Write-Fail "DC01 couldn't reach APP01 to check its applied policy: $($_.Exception.Message)"
        Write-Hint 'Make sure APP01 is running, then rerun Verify.'
        throw 'Verification stopped.'
    }

    if ($state.Caption -eq $expected.Caption -and $state.Text -eq $expected.Text) {
        Write-Pass 'APP01 shows the server logon banner.'
    } else {
        Write-Fail "APP01's banner is ""$($state.Caption)"", not ""$($expected.Caption)""."
        Write-Hint 'On APP01, run gpresult /h C:\gp.html and see which GPO wins legalnoticecaption.'
        $failed++
    }

    if ($state.HideLastUser -eq 1) {
        Write-Pass 'APP01 hides the last signed-in user, from the domain baseline.'
    } else {
        Write-Fail "APP01 doesn't get dontdisplaylastusername from $domainGpo."
        Write-Hint 'On APP01, run gpresult /r /scope computer and compare Applied with Filtered Out.'
        $failed++
    }

    Write-Output "GPOs applied on APP01, lowest to highest precedence: $($state.Applied -join ' -> ')"

    $groupDn = (Get-ADGroup $serverGroup).DistinguishedName
    if ($failed -gt 0 -and (Get-App01).MemberOf -contains $groupDn -and
        $state.Applied -notcontains $serverGpo) {
        Write-Hint 'APP01 is in Lab Servers, but a computer only picks up new group membership with a new'
        Write-Hint 'Kerberos ticket. Restart APP01, or run klist -li 0x3e7 purge on APP01, then verify again.'
    }

    if ($failed -gt 0) {
        throw "$failed check(s) failed. Keep investigating, then rerun Verify."
    }
    Write-Pass 'All checks passed. APP01 gets the right policy, and workstations are unaffected.'
}

switch ($Action) {
    'Reset'  { Reset-Lab }
    'Break'  { Invoke-Break $Scenario }
    'Verify' { Test-Lab }
}
