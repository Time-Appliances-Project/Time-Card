Set-StrictMode -Version 2.0
$ErrorActionPreference='Stop'
function Get-NormalizedPeHash([string]$Path,[int]$OriginalLength=0) {
 $bytes=[IO.File]::ReadAllBytes($Path)
 if($bytes.Length -lt 256 -or $bytes[0] -ne 0x4d -or $bytes[1] -ne 0x5a){throw 'Invalid executable'}
 $pe=[BitConverter]::ToInt32($bytes,60)
 if($pe -lt 0 -or $pe -gt $bytes.Length-152 -or [BitConverter]::ToUInt32($bytes,$pe) -ne 0x4550){throw 'Invalid PE header'}
 $optional=$pe+24
 $magic=[BitConverter]::ToUInt16($bytes,$optional)
 if($magic -eq 0x20b){$security=$optional+112+32}elseif($magic -eq 0x10b){$security=$optional+96+32}else{throw 'Unsupported PE format'}
 $certificate=[BitConverter]::ToUInt32($bytes,$security)
 $certificateLength=[BitConverter]::ToUInt32($bytes,$security+4)
 if($certificate){
  if($certificate -lt $security+8 -or [long]$certificate+$certificateLength -ne $bytes.Length){throw 'Unexpected certificate layout'}
  $length=[int]$certificate
 }else{$length=$bytes.Length}
 if($OriginalLength -and $length -ne $OriginalLength){throw 'Signing changed executable payload length'}
 $copy=New-Object byte[] $length
 [Array]::Copy($bytes,$copy,$length)
 [Array]::Clear($copy,$optional+64,4)
 [Array]::Clear($copy,$security,8)
 $sha=[Security.Cryptography.SHA256]::Create()
 try{return [BitConverter]::ToString($sha.ComputeHash($copy)).Replace('-','')}finally{$sha.Dispose()}
}
function Assert-SameExecutable([string]$Original,[string]$Signed) {
 $length=(Get-Item -LiteralPath $Original).Length
 if((Get-NormalizedPeHash $Original) -ne (Get-NormalizedPeHash $Signed $length)){throw 'The signed executable differs from the qualified executable payload'}
}
function Assert-Authenticode([string]$Path) {
 $signature=Get-AuthenticodeSignature -LiteralPath $Path
 if($signature.Status -ne 'Valid'){throw "Signature verification failed: $Path ($($signature.Status))"}
 return $signature
}
