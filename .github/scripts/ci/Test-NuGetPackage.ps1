param(
    [Parameter(Mandatory)]
    [string]$PackagePath
)

$ErrorActionPreference = 'Stop'
$expectedFrameworks = @('net8.0', 'net10.0', 'net11.0')
$consumerRoot = Join-Path (Split-Path -Parent (Resolve-Path -LiteralPath $PackagePath)) '.consumer-validation'
$consumerPackages = Join-Path $consumerRoot '.packages'
$previousNuGetPackages = $env:NUGET_PACKAGES

function Assert-ArchiveEntry {
    param(
        [System.IO.Compression.ZipArchive]$Archive,
        [string]$Path,
        [string]$Description
    )

    $entry = $Archive.Entries | Where-Object {
        $_.FullName.Equals($Path, [StringComparison]::OrdinalIgnoreCase)
    } | Select-Object -First 1
    if (-not $entry) {
        throw "$Description was not found in the archive: $Path"
    }

    return $entry
}

function Invoke-DotNet {
    param([string[]]$Arguments)

    & dotnet @Arguments
    if ($LASTEXITCODE -ne 0) {
        throw "dotnet $($Arguments -join ' ') failed with exit code $LASTEXITCODE."
    }
}

if (-not (Test-Path -LiteralPath $PackagePath -PathType Leaf)) {
    throw "NuGet package was not found: $PackagePath"
}

Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem

$resolvedPackage = (Resolve-Path -LiteralPath $PackagePath).Path
$symbolPackage = [System.IO.Path]::ChangeExtension($resolvedPackage, '.snupkg')
$packageArchive = [System.IO.Compression.ZipFile]::OpenRead($resolvedPackage)
try {
    $nuspecEntry = $packageArchive.Entries | Where-Object {
        $_.Name.EndsWith('.nuspec', [StringComparison]::OrdinalIgnoreCase)
    } | Select-Object -First 1
    if (-not $nuspecEntry) {
        throw 'Package does not contain a nuspec.'
    }

    $reader = [System.IO.StreamReader]::new($nuspecEntry.Open())
    try {
        [xml]$nuspec = $reader.ReadToEnd()
    }
    finally {
        $reader.Dispose()
    }

    $metadata = $nuspec.package.metadata
    $packageId = [string]$metadata.id
    $packageVersion = [string]$metadata.version
    $requiredMetadata = @{
        id = $packageId
        version = $packageVersion
        authors = [string]$metadata.authors
        description = [string]$metadata.description
        tags = [string]$metadata.tags
        projectUrl = [string]$metadata.projectUrl
        readme = [string]$metadata.readme
        icon = [string]$metadata.icon
        license = [string]$metadata.license
        repositoryUrl = [string]$metadata.repository.url
    }

    foreach ($item in $requiredMetadata.GetEnumerator()) {
        if ([string]::IsNullOrWhiteSpace([string]$item.Value)) {
            throw "Package metadata '$($item.Key)' is required."
        }
    }

    if ([string]$metadata.license.type -ne 'expression') {
        throw "Package license must use an expression."
    }
    if ([string]$metadata.repository.type -ne 'git') {
        throw "Package repository type must be 'git'."
    }

    $null = Assert-ArchiveEntry -Archive $packageArchive -Path ([string]$metadata.readme) -Description 'Package README'
    $null = Assert-ArchiveEntry -Archive $packageArchive -Path ([string]$metadata.icon) -Description 'Package icon'

    foreach ($framework in $expectedFrameworks) {
        $null = Assert-ArchiveEntry -Archive $packageArchive -Path "lib/$framework/$packageId.dll" -Description "Library asset for $framework"
    }

    foreach ($group in @($metadata.dependencies.group)) {
        $targetFramework = [string]$group.targetFramework
        if ($targetFramework -notin $expectedFrameworks) {
            continue
        }

        $targetMajor = [int]([regex]::Match($targetFramework, '^net(?<major>\d+)\.').Groups['major'].Value)
        foreach ($dependency in @($group.dependency)) {
            $id = [string]$dependency.id
            if ($id -notmatch '^(Microsoft|System)\.') {
                continue
            }

            $versionText = ([string]$dependency.version).TrimStart('[(').Split(',', 2)[0]
            if ([version]$versionText -gt [version]::new($targetMajor, 99, 0)) {
                throw "Dependency $id $versionText exceeds $targetFramework's major version."
            }
        }
    }
}
finally {
    $packageArchive.Dispose()
}

if (-not (Test-Path -LiteralPath $symbolPackage -PathType Leaf)) {
    throw "Symbol package was not found: $symbolPackage"
}

$symbolArchive = [System.IO.Compression.ZipFile]::OpenRead($symbolPackage)
try {
    foreach ($framework in $expectedFrameworks) {
        $pdb = $symbolArchive.Entries | Where-Object {
            $_.FullName.Equals("lib/$framework/$packageId.pdb", [StringComparison]::OrdinalIgnoreCase)
        }
        if (-not $pdb) {
            throw "Symbol package does not contain a PDB for $framework."
        }
    }
}
finally {
    $symbolArchive.Dispose()
}

if (Test-Path -LiteralPath $consumerRoot) {
    Remove-Item -LiteralPath $consumerRoot -Recurse -Force
}
New-Item -ItemType Directory -Path $consumerRoot | Out-Null
$env:NUGET_PACKAGES = $consumerPackages

try {
    foreach ($framework in $expectedFrameworks) {
        $projectDirectory = Join-Path $consumerRoot $framework
        $projectFile = Join-Path $projectDirectory 'PackageConsumer.csproj'
        New-Item -ItemType Directory -Path $projectDirectory | Out-Null

        @"
<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup>
    <TargetFramework>$framework</TargetFramework>
    <OutputType>Exe</OutputType>
    <IsPackable>false</IsPackable>
    <TreatWarningsAsErrors>true</TreatWarningsAsErrors>
  </PropertyGroup>
  <ItemGroup>
    <PackageReference Include="$packageId" Version="$packageVersion" />
  </ItemGroup>
</Project>
"@ | Set-Content -LiteralPath $projectFile -Encoding utf8

        @"
using System.Reflection;
using System;

var assembly = Assembly.Load("$packageId");
Console.WriteLine(assembly.FullName);
"@ | Set-Content -LiteralPath (Join-Path $projectDirectory 'Program.cs') -Encoding utf8

        $restoreConfig = Join-Path $projectDirectory 'NuGet.Config'
        @"
<configuration>
  <packageSources>
    <clear />
    <add key="package-under-test" value="$(Split-Path -Parent $resolvedPackage)" />
    <add key="nuget.org" value="https://api.nuget.org/v3/index.json" />
  </packageSources>
</configuration>
"@ | Set-Content -LiteralPath $restoreConfig -Encoding utf8

        Invoke-DotNet @('restore', $projectFile, '--force', '--no-cache', "--configfile=$restoreConfig")
        Invoke-DotNet @('build', $projectFile, '--configuration', 'Release', '--no-restore', '-warnaserror')
    }
}
finally {
    $env:NUGET_PACKAGES = $previousNuGetPackages
    Remove-Item -LiteralPath $consumerRoot -Recurse -Force -ErrorAction SilentlyContinue
}

Write-Host "Validated package metadata, assets, symbols, and real consumers for: $($expectedFrameworks -join ', ')."
