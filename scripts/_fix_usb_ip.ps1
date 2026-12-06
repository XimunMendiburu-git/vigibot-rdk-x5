$ErrorActionPreference = "Continue"
$alias = "Ethernet 2"
Write-Host "Configuring $alias ..."
Disable-NetAdapter -Name $alias -Confirm:$false -ErrorAction SilentlyContinue
Start-Sleep 2
Enable-NetAdapter -Name $alias -Confirm:$false
Start-Sleep 3
Get-NetIPAddress -InterfaceAlias $alias -AddressFamily IPv4 -ErrorAction SilentlyContinue |
  Remove-NetIPAddress -Confirm:$false -ErrorAction SilentlyContinue
Get-NetRoute -InterfaceAlias $alias -ErrorAction SilentlyContinue |
  Where-Object { $_.DestinationPrefix -like "192.168.*" -or $_.DestinationPrefix -eq "0.0.0.0/0" } |
  Remove-NetRoute -Confirm:$false -ErrorAction SilentlyContinue
Set-NetIPInterface -InterfaceAlias $alias -Dhcp Disabled -ErrorAction SilentlyContinue
New-NetIPAddress -InterfaceAlias $alias -IPAddress "192.168.128.100" -PrefixLength 24 -ErrorAction Stop
Write-Host "OK"
Get-NetIPAddress -InterfaceAlias $alias -AddressFamily IPv4 | Format-Table IPAddress, PrefixLength
ping -n 4 -w 1000 192.168.128.10
ping -n 2 -w 1000 192.168.128.11
arp -a | findstr 192.168.128
