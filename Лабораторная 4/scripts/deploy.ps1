[CmdletBinding()]
param(
    [string]$Database = 'deda_pizza',
    [string]$DbUser = 'postgres',
    [int]$Port = 5432,
    [string]$Psql = 'psql',
    [switch]$Reset
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$arguments = @(
    '-X', '-h', 'localhost', '-p', $Port, '-U', $DbUser, '-d', $Database,
    '-v', 'ON_ERROR_STOP=1', '--single-transaction'
)

if ($Reset) {
    $arguments += @('-c', 'DROP SCHEMA IF EXISTS deda_pizza CASCADE;')
}
$arguments += @('-f', (Join-Path $root 'db/install.sql'))

$env:PGCLIENTENCODING = 'UTF8'
& $Psql @arguments
if ($LASTEXITCODE -ne 0) {
    throw "PostgreSQL deployment failed (psql exit code $LASTEXITCODE)."
}
