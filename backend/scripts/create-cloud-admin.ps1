$ErrorActionPreference = 'Stop'
$backendDirectory = Split-Path -Parent $PSScriptRoot
$secureDatabasePassword = $null
$secureAdminPassword = $null
$databasePasswordPointer = [IntPtr]::Zero
$adminPasswordPointer = [IntPtr]::Zero

try {
  $env:MYSQL_HOST = 'gateway01.ap-northeast-1.prod.aws.tidbcloud.com'
  $env:MYSQL_PORT = '4000'
  $env:MYSQL_DATABASE = 'test'
  $env:MYSQL_SSL = 'true'
  $env:MYSQL_USER = Read-Host 'Utilisateur TiDB (USERNAME dans Connect)'

  $secureDatabasePassword = Read-Host 'Mot de passe TiDB (saisie masquée)' -AsSecureString
  $databasePasswordPointer = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secureDatabasePassword)
  $env:MYSQL_PASSWORD = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($databasePasswordPointer)

  $env:ADMIN_INITIAL_EMAIL = Read-Host 'Adresse e-mail du nouvel administrateur'
  $env:ADMIN_INITIAL_DISPLAY_NAME = Read-Host 'Nom affiché du nouvel administrateur'
  $secureAdminPassword = Read-Host 'Mot de passe du nouvel administrateur (8 caractères minimum, saisie masquée)' -AsSecureString
  $adminPasswordPointer = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secureAdminPassword)
  $env:ADMIN_INITIAL_PASSWORD = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($adminPasswordPointer)

  Push-Location $backendDirectory
  try {
    & npm.cmd run admin:create
    if ($LASTEXITCODE -ne 0) {
      throw 'Échec de création. Vérifiez le message ci-dessus et les identifiants saisis.'
    }
  } finally {
    Pop-Location
  }
} finally {
  if ($databasePasswordPointer -ne [IntPtr]::Zero) {
    [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($databasePasswordPointer)
  }
  if ($adminPasswordPointer -ne [IntPtr]::Zero) {
    [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($adminPasswordPointer)
  }
  if ($secureDatabasePassword) {
    $secureDatabasePassword.Dispose()
  }
  if ($secureAdminPassword) {
    $secureAdminPassword.Dispose()
  }
  foreach ($name in 'MYSQL_HOST', 'MYSQL_PORT', 'MYSQL_DATABASE', 'MYSQL_SSL', 'MYSQL_USER', 'MYSQL_PASSWORD', 'ADMIN_INITIAL_EMAIL', 'ADMIN_INITIAL_DISPLAY_NAME', 'ADMIN_INITIAL_PASSWORD') {
    Remove-Item "Env:\$name" -ErrorAction SilentlyContinue
  }
}
