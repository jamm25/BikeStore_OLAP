<#
.SYNOPSIS
Tests the local SQLEXPRESS connection using the current Windows session.
.DESCRIPTION
Read-only diagnostic. Does not change SQL configuration, accounts or data.
Run from a fresh PowerShell window to compare with the agent execution context:
    .\scripts\Test-SqlConnection.ps1
No password or current Windows account name is collected or printed.
#>
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Data

$builder = New-Object System.Data.SqlClient.SqlConnectionStringBuilder
$builder['Data Source'] = 'lpc:.\SQLEXPRESS'
$builder['Initial Catalog'] = 'master'
$builder['Integrated Security'] = $true
$builder['Encrypt'] = $true
# This probe uses shared memory on this computer only.
$builder['TrustServerCertificate'] = $true
$builder['Connect Timeout'] = 5
$builder['Pooling'] = $false
$builder['Application Name'] = 'BikeStoresReadOnlyDiagnostic'

$connection = New-Object System.Data.SqlClient.SqlConnection $builder.ConnectionString
try {
    $connection.Open()
    $command = $connection.CreateCommand()
    $command.CommandTimeout = 5
    $command.CommandText = @'
SELECT CAST(1 AS int) AS ConnectionOK,
       CAST(SERVERPROPERTY('ProductVersion') AS varchar(50)) AS ProductVersion,
       CASE WHEN DB_ID(N'BikeStores') IS NULL THEN 0 ELSE 1 END AS BikeStoresVisible;
'@
    $reader = $command.ExecuteReader()
    try {
        if ($reader.Read()) {
            [pscustomobject]@{
                ConnectionOK = [int]$reader['ConnectionOK']
                ProductVersion = [string]$reader['ProductVersion']
                BikeStoresVisible = [int]$reader['BikeStoresVisible']
            } | Format-List
        }
    }
    finally {
        $reader.Dispose()
        $command.Dispose()
    }
    Write-Output 'Windows authentication works in this PowerShell session.'
    Write-Output 'If the same probe fails only in the agent, the execution contexts differ.'
}
catch {
    $failure = $_.Exception
    while ($failure.InnerException) { $failure = $failure.InnerException }
    Write-Output ('Connection failed: ' + $failure.Message)
    Write-Output 'No SQL Server settings or data were changed.'
    exit 1
}
finally {
    $connection.Dispose()
}
