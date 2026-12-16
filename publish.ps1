param([string]$Backend,[string]$SubName,[string]$File,[switch]$DryRun,[switch]$NoVerify)
$ErrorActionPreference='Stop'
function Get-OptionalProperty($Object,[string]$Name){
  if($null -eq $Object){ return $null }
  $property=$Object.PSObject.Properties[$Name]
  if($null -eq $property){ return $null }
  return $property.Value
}
$d=if($PSScriptRoot){$PSScriptRoot}else{(Get-Location).Path}
$cfgPath=Join-Path $d 'publish.config.json'
if(-not $Backend -or -not $SubName){
  if(Test-Path -LiteralPath $cfgPath){ $c=Get-Content -LiteralPath $cfgPath -Raw -Encoding UTF8|ConvertFrom-Json; if(-not $Backend){$Backend=$c.backend}; if(-not $SubName){$SubName=$c.subName}; if(-not $File){$File=$c.file} }
}
if(-not $File){ $File='nodes-clash.yaml' }
if(-not $Backend -or -not $SubName){ throw 'missing config: backend + subName required' }
$path=if([IO.Path]::IsPathRooted($File)){$File}else{Join-Path $d $File}
if(-not (Test-Path -LiteralPath $path)){ throw ('file not found: ' + [IO.Path]::GetFileName($path)) }
$proxy=$null
try {
  $t=New-Object Net.Sockets.TcpClient
  $t.Connect('127.0.0.1',7897)
  $t.Close()
  $proxy='http://127.0.0.1:7897'
} catch {}
$yaml=[IO.File]::ReadAllText($path,[Text.Encoding]::UTF8) -replace "`r`n","`n"
$count=@($yaml -split "`n" | Where-Object { $_ -match 'type: http' }).Count
if($count -le 0){ throw 'refusing to publish an empty proxy list' }
$body=@{ content = $yaml; noCache = $true } | ConvertTo-Json -Depth 4 -Compress
$enc=[uri]::EscapeDataString($SubName)
$uri=$Backend.TrimEnd('/') + '/api/sub/' + $enc
if($DryRun){ 'DRY RUN -> PATCH subscription "' + $SubName + '" (' + $count + ' proxies, ' + $yaml.Length + ' chars)'; return }
$p=@{}; if($proxy){ $p['Proxy']=$proxy }
$r=Invoke-RestMethod -Uri $uri -Method Patch -ContentType 'application/json; charset=utf-8' -Body ([Text.Encoding]::UTF8.GetBytes($body)) -TimeoutSec 60 @p
$rCode=Get-OptionalProperty $r 'code'
$rData=Get-OptionalProperty $r 'data'
if($rCode -and $rCode -ne 0 -and -not $rData){ throw ('substore rejected PATCH with code ' + $rCode) }
'PATCH sent: ' + $count + ' proxies, ' + $yaml.Length + ' chars'
if(-not $NoVerify){
  Start-Sleep -Seconds 2
  $g=Invoke-RestMethod -Uri $uri -Method Get -TimeoutSec 40 @p
  $gCode=Get-OptionalProperty $g 'code'
  $gData=Get-OptionalProperty $g 'data'
  if($gCode -and $gCode -ne 0 -and -not $gData){ throw ('substore rejected GET with code ' + $gCode) }
  $remoteValue=Get-OptionalProperty $gData 'content'
  if($null -eq $remoteValue){ throw 'VERIFY FAILED: remote response has no content' }
  $remote=([string]$remoteValue -replace "`r`n","`n")
  if($remote.Length -gt 0 -and $remote[0] -eq [char]0xFEFF){ $remote=$remote.Substring(1) }
  $rc=@($remote -split "`n" | Where-Object { $_ -match 'type: http' }).Count
  'remote now: ' + $rc + ' proxies, ' + $remote.Length + ' chars'
  if($rc -ne $count){ throw ('VERIFY FAILED: local ' + $count + ' vs remote ' + $rc) }
  $h1=(Get-FileHash -InputStream ([IO.MemoryStream]::new([Text.Encoding]::UTF8.GetBytes($yaml))) -Algorithm SHA256).Hash
  $h2=(Get-FileHash -InputStream ([IO.MemoryStream]::new([Text.Encoding]::UTF8.GetBytes($remote))) -Algorithm SHA256).Hash
  'content hash match: ' + ($h1 -eq $h2)
  if($h1 -ne $h2){ throw 'VERIFY FAILED: remote SHA-256 does not match local content' }
}
'publish OK -> ' + $SubName
