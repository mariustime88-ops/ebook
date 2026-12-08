$ErrorActionPreference = 'Stop'
$backendDirectory = Split-Path -Parent $PSScriptRoot
$environmentFile = Join-Path $backendDirectory '.env'

if (-not (Test-Path $environmentFile)) {
  throw 'backend/.env est introuvable. Copiez .env.example vers .env, puis configurez MySQL avant de continuer.'
}

$environment = (Read-Host 'Environnement SasPay (sandbox/live, défaut: sandbox)').Trim().ToLowerInvariant()
if ([string]::IsNullOrWhiteSpace($environment)) {
  $environment = 'sandbox'
}
if ($environment -notin @('sandbox', 'live')) {
  throw 'Environnement invalide. Choisissez sandbox ou live.'
}
if ($environment -eq 'live') {
  $confirmation = Read-Host 'Le mode live débite réellement les clients. Tapez LIVE pour confirmer'
  if ($confirmation -cne 'LIVE') {
    throw 'Configuration live annulée. Aucune modification effectuée.'
  }
}

$keyPrefix = if ($environment -eq 'live') { 'sk_live_' } else { 'sk_test_' }
$secureKey = Read-Host "Collez la nouvelle clé SasPay $environment (saisie masquée)" -AsSecureString
$keyPointer = [IntPtr]::Zero

try {
  $keyPointer = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secureKey)
  $secretKey = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($keyPointer)
  if (-not $secretKey.StartsWith($keyPrefix, [StringComparison]::Ordinal) -or $secretKey.Length -le $keyPrefix.Length) {
    throw "La clé doit commencer par $keyPrefix. Aucune modification effectuée."
  }

  $lines = [System.Collections.Generic.List[string]]::new()
  $lines.AddRange([System.IO.File]::ReadAllLines($environmentFile))
  $settings = @{
    SASPAY_ENVIRONMENT = $environment
    SASPAY_SECRET_KEY = $secretKey
  }

  foreach ($setting in $settings.GetEnumerator()) {
    $found = $false
    for ($index = 0; $index -lt $lines.Count; $index++) {
      if ($lines[$index] -match ('^\s*' + [regex]::Escape($setting.Key) + '\s*=')) {
        $lines[$index] = "$($setting.Key)=$($setting.Value)"
        $found = $true
        break
      }
    }
    if (-not $found) {
      $lines.Add("$($setting.Key)=$($setting.Value)")
    }
  }

  [System.IO.File]::WriteAllLines(
    $environmentFile,
    $lines,
    [System.Text.UTF8Encoding]::new($false)
  )
  Write-Output "Clé SasPay $environment enregistrée dans backend/.env sans l’afficher. Redémarrez ensuite l’API."
}
finally {
  if ($keyPointer -ne [IntPtr]::Zero) {
    [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($keyPointer)
  }
  if ($secureKey) {
    $secureKey.Dispose()
  }
  $secretKey = $null
}
