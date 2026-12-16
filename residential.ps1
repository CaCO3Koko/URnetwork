param([string]$Src='nodes-clash.yaml',[string]$Txt='nodes.txt',[string]$Out='nodes-residential.yaml')
$ErrorActionPreference='Stop'
$d=if($PSScriptRoot){$PSScriptRoot}else{(Get-Location).Path}
$p1=if([IO.Path]::IsPathRooted($Src)){$Src}else{Join-Path $d $Src}
$p2=if([IO.Path]::IsPathRooted($Txt)){$Txt}else{Join-Path $d $Txt}
$p3=if([IO.Path]::IsPathRooted($Out)){$Out}else{Join-Path $d $Out}
$yl=Get-Content $p1 -Encoding UTF8
$proxies=@()
foreach($l in $yl){ if($l -match '^\s+- \{name: "([^"]+)", type: http, server: ([^,]+), port: (\d+), username: ([^,]+),'){ $proxies += [pscustomobject]@{name=$matches[1];server=$matches[2].Trim();port=[int]$matches[3];user=$matches[4].Trim()} } }
$isps=@()
foreach($l in (Get-Content $p2 -Encoding UTF8)){ if($l -match '^https://'){ $c=($l -split '# ')[-1]; $c=($c -replace '^[^ ]+/[^ ]+ ',''); $isps += $c } }
$dc='3xK Tech|Clouvider|Innova Communications|GoCodeIT|DigitalVirt|Hostkey|Hetzner|OVH|Contabo|Vultr|DigitalOcean|Linode|M247|Zenlayer|Alibaba|Tencent|Amazon|Google LLC|Microsoft|Oracle|Cloudflare'
$keep=@()
for($i=0;$i -lt $proxies.Count;$i++){
  $isp=if($i -lt $isps.Count){$isps[$i]}else{''}
  if($isp -notmatch $dc){ $keep += $proxies[$i] }
}
$sb=New-Object System.Text.StringBuilder
[void]$sb.AppendLine('proxies:')
foreach($p in $keep){ [void]$sb.AppendLine(('  - {{name: "{0}", type: http, server: {1}, port: {2}, username: {3}, password: "x", tls: true, sni: {1}, skip-cert-verify: true}}' -f $p.name,$p.server,$p.port,$p.user)) }
[IO.File]::WriteAllText($p3,$sb.ToString(),[Text.UTF8Encoding]::new($true))
('residential: ' + $keep.Count + ' / ' + $proxies.Count)