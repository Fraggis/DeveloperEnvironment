function Get-PreflightContentHash {
    param([byte[]]$Bytes)

    if ($null -ne $Bytes) {
        [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($Bytes)).ToLowerInvariant()
    }
}

function Get-PreflightFailureStatus {
    param([string]$Message)

    if ($Message -match '^(?:(?:User receipt|Receipt(?: ownership)?|Managed section|Dependency destination|User dependency destination) conflict\b|Cannot publish\b|(?:User )?Destination .*(?:different file|already exists))') {
        return 'conflict'
    }
    'unavailable'
}

function Assert-PreflightSource {
    param([string]$Root, [string]$Repository, [string]$Revision)

    $top = Get-GitPath $Root '--show-toplevel'
    if ([IO.Path]::GetRelativePath($Root, $top) -ne '.') {
        throw 'ConfigurationRoot must select the approved source worktree root.'
    }
    $origin = & git -C $Root remote get-url origin 2>$null
    if ($LASTEXITCODE -ne 0 -or $origin -cne $Repository) {
        throw 'Source origin does not match the caller-approved repository.'
    }
    if ((Get-GitPath $Root @('--verify', 'HEAD^{commit}')) -cne $Revision) {
        throw 'Source HEAD does not match the caller-approved revision.'
    }
    $dirty = @(& git --no-optional-locks --no-lazy-fetch -C $Root -c core.fsmonitor=false status --porcelain=v1 --untracked-files=all --ignored 2>$null)
    if ($LASTEXITCODE -ne 0 -or $dirty.Count) {
        throw 'Source worktree cannot be verified clean (including ignored files).'
    }
    $tracked = @(& git -C $Root ls-files -v 2>$null)
    if ($LASTEXITCODE -ne 0 -or @($tracked | Where-Object { $_ -cnotmatch '^H ' }).Count) {
        throw 'Source index contains entries that cannot be inspected as ordinary tracked files.'
    }
}

function Get-DEEngineeringPreflight {
    <#
    .SYNOPSIS
    Inspects configuration evidence for one explicitly selected Git worktree.
    .DESCRIPTION
    Compares installed project packages and applicable user packages with an approved local
    source revision using receipt discovery and installer planning. Does not fetch, install,
    recover transactions, run execution probes, or inspect effective client discovery.
    .PARAMETER ProjectPath
    Path in the selected Git worktree.
    .PARAMETER ConfigurationRoot
    Root of the clean local Git checkout containing the configuration packages.
    .PARAMETER SourceRepository
    Exact origin URL of the caller-approved configuration repository.
    .PARAMETER SourceRevision
    Full commit ID resolved by the caller from an approved ref or explicit pin.
    .PARAMETER UserConfiguration
    Names of additional user packages relevant to this invocation. Project user dependencies
    are inspected automatically. Missing named packages do not authorize a new installation.
    .PARAMETER Portable
    Return only allowlisted run and status fields, without local evidence or raw diagnostics.
    .EXAMPLE
    Get-DEEngineeringPreflight -ProjectPath . -ConfigurationRoot ../Configurations -SourceRepository $approvedOrigin -SourceRevision $approvedCommit -UserConfiguration Codex
    .OUTPUTS
    System.Management.Automation.PSCustomObject
    .LINK
    https://github.com/Fraggis/DeveloperEnvironment/blob/main/Docs/CommandReference.md
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][string]$ProjectPath,
        [Parameter(Mandatory)][string]$ConfigurationRoot,
        [Parameter(Mandatory)][string]$SourceRepository,
        [Parameter(Mandatory)][ValidatePattern('^(?:[0-9a-f]{40}|[0-9a-f]{64})$')][string]$SourceRevision,
        [string[]]$UserConfiguration = @(),
        [switch]$Portable
    )

    $ErrorActionPreference = 'Stop'
    $started = [DateTimeOffset]::UtcNow
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $checks = [Collections.Generic.List[object]]::new()
    $scope = $null
    $source = [ordered]@{
        repository = $SourceRepository; revision = $SourceRevision.ToLowerInvariant()
        root = $null; rootIdentity = $null; approval = 'caller-supplied'; remoteFreshness = 'not-checked'
    }
    $sourceReady = $false
    try {
        $source.root = Convert-Path -LiteralPath $ConfigurationRoot
        Assert-PreflightSource -Root $source.root -Repository $source.repository -Revision $source.revision
        $sourceReady = $true
        $checks.Add([pscustomobject]@{ check = 'source'; status = 'observed' })
    }
    catch {
        $checks.Add([pscustomobject]@{ check = 'source'; status = 'unavailable'; diagnostic = $_.Exception.Message })
    }

    $projectReady = $false
    try {
        $projectRoot = [IO.Path]::GetFullPath((Get-GitPath (Convert-Path -LiteralPath $ProjectPath) '--show-toplevel'))
        $scope = [ordered]@{
            worktree = $projectRoot
            gitDirectory = Get-GitPath $projectRoot '--absolute-git-dir'
            head = Get-GitPath $projectRoot @('--verify', 'HEAD^{commit}')
        }
        if (@(Get-PendingProjectJournal -Root $projectRoot).Count) {
            throw 'Pending project recovery prevents inspection.'
        }
        $projectReceipts = @(Get-ConfigurationReceiptCatalog -ProjectRoot $projectRoot)
        $projectReady = $true
        $checks.Add([pscustomobject]@{
            check = 'project-discovery'
            status = if ($projectReceipts.Count) { 'observed' } else { 'not-managed' }
        })
    }
    catch {
        $checks.Add([pscustomobject]@{
            check = 'project-discovery'; status = Get-PreflightFailureStatus $_.Exception.Message
            diagnostic = $_.Exception.Message
        })
    }

    $userCatalogReady = $false
    if ($sourceReady) {
        $origin = $null
        try {
            $origin = Get-ConfigurationRootOrigin $source.root
            $source.rootIdentity = $origin.identity
        }
        catch {
            $checks.Add([pscustomobject]@{ check = 'source-identity'; status = 'unavailable'; diagnostic = $_.Exception.Message })
        }

        $userRequests = [Collections.Generic.List[object]]::new()
        $projectOwners = [Collections.Generic.List[object]]::new()
        foreach ($name in $UserConfiguration | Sort-Object -Unique) {
            $userRequests.Add(@{ Name = $name; Owner = $null; Project = $null; Manifest = $null })
        }
        if ($projectReady -and $origin) {
            foreach ($receipt in $projectReceipts | Sort-Object Configuration) {
                $row = [ordered]@{
                    check = 'project-package'; package = $receipt.Configuration; status = 'unavailable'
                    receiptPath = $receipt.Path; installationId = $receipt.InstallationId
                    receiptHash = Get-PreflightContentHash $receipt.OriginalBytes
                }
                try {
                    Assert-ReceiptRootMatch -Recorded $receipt.ConfigurationRoot -Actual $origin -Label 'configuration root'
                    $plan = New-ConfigurationPlan -ProjectPath $projectRoot -ConfigurationRoot $source.root `
                        -Configuration $receipt.Configuration -EnableProjectV2
                    Assert-ConfigurationPlanContract $plan
                    if (-not $plan.Receipt -or (Get-PreflightContentHash $plan.Receipt.OriginalBytes) -cne $row.receiptHash) {
                        throw 'Project receipt changed during inspection.'
                    }
                    $row.userDependencies = @($plan.UserScopeDependencies)
                    $owner = Get-ProjectDependencyOwnerKey -ProjectRoot $projectRoot -Configuration $receipt.Configuration `
                        -InstallationId $receipt.InstallationId
                    $projectOwners.Add(@{
                        Name = $receipt.Configuration; Id = $receipt.InstallationId
                        Key = $owner; Dependencies = $row.userDependencies
                    })
                    if ($plan.UserScopeDependencies.Count) {
                        $manifest = Get-ConfigurationManifest -ConfigurationRoot $source.root -Configuration $receipt.Configuration
                        $userRequests.Add(@{
                            Name = $receipt.Configuration; Owner = $owner
                            Project = $receipt.Configuration; Manifest = $manifest
                        })
                    }
                    $row.files = @(
                        foreach ($entry in $plan.Entries) {
                            [pscustomobject]@{
                                destination = $entry.RelativePath; provider = $entry.ProviderPackage
                                published = $entry.Published; mode = $entry.InstallMode
                                action = $entry.Action; receiptOwned = $entry.ReceiptOwned
                                expectedPayloadHash = Get-PreflightContentHash $entry.SourceBytes
                                observedFileHash = Get-PreflightContentHash $entry.OriginalBytes
                            }
                        }
                    )
                    $row.exclusionsChanged = $plan.ExcludeChanged -or $plan.ExcludeClaimsChanged
                    $row.releases = @(
                        foreach ($release in $plan.DependencyReleases) {
                            [pscustomobject]@{
                                destination = $release.Entry.Destination
                                action = if ($release.RemoveDestination) { 'remove' } else { 'preserve-shared' }
                            }
                        }
                    )
                    $row.receiptChanged = $plan.ReceiptPath -cne $receipt.Path -or
                        $plan.Configuration -cne $receipt.Configuration -or
                        @($plan.Entries | Where-Object { $_.ReceiptMetadataChanged -or -not $_.ReceiptOwned }).Count -gt 0
                    $changedFiles = @($row.files | Where-Object Action -ne 'Unchanged')
                    $row.operation = if ($plan.HasPublication -and $changedFiles.Count -and
                        -not @($changedFiles | Where-Object { -not $_.Published }).Count -and
                        -not ($row.exclusionsChanged -or $row.releases.Count -or $row.receiptChanged)) {
                        'sync-to-destinations'
                    } else { 'install-project' }
                    $row.status = if ($row.exclusionsChanged -or $row.releases.Count -or $row.receiptChanged -or
                        $changedFiles.Count) { 'update-required' } else { 'up-to-date' }
                    $coveredDestinations = @($row.files | ForEach-Object destination) +
                        @($row.releases | ForEach-Object destination)
                    if (@($receipt.Files | Where-Object { $_.Destination -notin $coveredDestinations }).Count) {
                        $row.status = 'unavailable'
                        $row.diagnostic = 'The preview does not reconcile all former receipt mappings.'
                    }
                }
                catch {
                    $row.status = Get-PreflightFailureStatus $_.Exception.Message
                    $row.diagnostic = $_.Exception.Message
                }
                $checks.Add([pscustomobject]$row)
            }
        }

        if (($userRequests.Count -or $projectOwners.Count) -and $origin) {
            try {
                $userReceipts = @(Get-UserConfigurationReceiptCatalog -LocalAppDataPath $env:LOCALAPPDATA)
                $userCatalogReady = $true
                $checks.Add([pscustomobject]@{ check = 'user-discovery'; status = 'observed' })
            }
            catch {
                $checks.Add([pscustomobject]@{
                    check = 'user-discovery'; status = Get-PreflightFailureStatus $_.Exception.Message
                    diagnostic = $_.Exception.Message
                })
            }
        }
        if ($userCatalogReady) {
            foreach ($owner in $projectOwners) {
                $unsupported = @(
                    foreach ($userReceipt in $userReceipts) {
                        if ($userReceipt.SchemaVersion -eq 1) {
                            $matching = @($userReceipt.Dependents | Where-Object { $_.Key -like "project|*|$($owner.Id)|*" })
                            if ($matching.Count -and ($userReceipt.Configuration -notin $owner.Dependencies -or
                                @($matching | Where-Object Key -ne $owner.Key).Count)) { $userReceipt.Configuration }
                        }
                        elseif (@($userReceipt.Dependents | Where-Object {
                            $_.Scope -eq 'project' -and $_.InstallationId -eq $owner.Id
                        }).Count) { $userReceipt.Configuration }
                    }
                )
                if ($unsupported.Count) {
                    $checks.Add([pscustomobject]@{
                        check = 'project-user-ownership'; status = 'unavailable'; package = $owner.Name
                        userPackages = $unsupported
                        diagnostic = 'Existing holder ownership is stale or outside supported reconciliation.'
                    })
                }
            }
            foreach ($request in $userRequests) {
                $row = [ordered]@{
                    check = 'user-package'; package = $request.Name; requiredBy = $request.Project
                    status = 'unavailable'; operation = if ($request.Owner) { 'install-project' } else { 'install-user' }
                }
                try {
                    $manifest = $request.Manifest
                    if (-not $manifest) {
                        $manifest = Get-ConfigurationManifest -ConfigurationRoot $source.root -Configuration $request.Name
                        if ($manifest.Scope -ne 'user') { throw 'Expected a user-scoped package.' }
                    }
                    $plan = Get-UserConfigurationInstallPlan -Manifest $manifest -ConfigurationRoot $source.root
                    $row.dependencies = @(
                        foreach ($operation in $plan.Operations) {
                            $receipt = $operation.Receipt
                            $registered = $receipt -and (-not $request.Owner -or
                                $request.Owner -in @($receipt.Dependents | ForEach-Object Key))
                            $prior = @($userReceipts | Where-Object Configuration -eq $operation.Name)
                            $receiptHash = if ($receipt) { Get-PreflightContentHash $receipt.OriginalBytes }
                            $status = if ($prior.Count -ne 1 -or -not $receipt -or
                                (Get-PreflightContentHash $prior[0].OriginalBytes) -cne $receiptHash) { 'unavailable' }
                            elseif (@($receipt.Files | Where-Object {
                                $_.destination -notin @($operation.Entries | ForEach-Object DestinationPath)
                            }).Count) {
                                'unavailable'
                            }
                            elseif (-not $registered -or $operation.Dependents.Count -ne $receipt.Dependents.Count -or
                                ($receipt.Dependencies -join "`n") -cne ($operation.Dependencies -join "`n") -or
                                @($operation.Entries | Where-Object Action -ne 'Unchanged').Count) { 'update-required' }
                            else { 'up-to-date' }
                            [pscustomobject]@{
                                package = $operation.Name; status = $status; receiptHash = $receiptHash
                                receiptPath = if ($receipt) { $receipt.Path }
                                installationId = if ($receipt) { $receipt.InstallationId }
                                explicit = if ($receipt) { $receipt.ExplicitInstall }
                                holderCount = if ($receipt) { $receipt.Dependents.Count }
                                projectHolderRegistered = if ($request.Owner) { [bool]$registered }
                                files = @(
                                    foreach ($entry in $operation.Entries) {
                                        $observed = $plan.Snapshots[$entry.Path]
                                        [pscustomobject]@{
                                            destination = [IO.Path]::GetRelativePath($plan.Root, $entry.Path)
                                            action = $entry.Action
                                            expectedFileHash = Get-PreflightContentHash $entry.Bytes
                                            observedFileHash = if ($observed.Existed) { Get-PreflightContentHash $observed.Bytes }
                                        }
                                    }
                                )
                            }
                        }
                    )
                    $row.status = if (-not $row.dependencies.Count -or 'unavailable' -in $row.dependencies.status) { 'unavailable' }
                        elseif ('update-required' -in $row.dependencies.status) { 'update-required' } else { 'up-to-date' }
                    if ($row.status -eq 'unavailable') {
                        $row.diagnostic = 'A required user receipt is missing, changed, or not fully reconciled by preview.'
                    }
                    if ($row.status -eq 'update-required' -and -not $request.Owner -and
                        @($row.dependencies | Where-Object { $_.package -eq $request.Name -and -not $_.explicit }).Count) {
                        $row.operation = 'resolve-user-owner'
                    }
                }
                catch {
                    $row.status = Get-PreflightFailureStatus $_.Exception.Message
                    $row.diagnostic = $_.Exception.Message
                }
                $checks.Add([pscustomobject]$row)
            }
        }
        if (-not ($userRequests.Count -or $projectOwners.Count)) {
            $checks.Add([pscustomobject]@{ check = 'user-discovery'; status = 'not-requested' })
        }
        try {
            Assert-PreflightSource -Root $source.root -Repository $source.repository -Revision $source.revision
            if ($scope -and (Get-GitPath $projectRoot @('--verify', 'HEAD^{commit}')) -cne $scope.head) {
                throw 'Selected worktree HEAD changed during inspection.'
            }
        }
        catch {
            $checks.Add([pscustomobject]@{ check = 'freshness'; status = 'unavailable'; diagnostic = $_.Exception.Message })
        }
    }

    $statuses = @($checks | ForEach-Object status)
    $result = [ordered]@{
        schema = 'developer-environment.engineering-preflight'
        schemaVersion = 1
        projection = 'portable'
        observationId = [guid]::NewGuid().ToString('D')
        startedUtc = $started.ToString('o')
        finishedUtc = [DateTimeOffset]::UtcNow.ToString('o')
        elapsedMilliseconds = $clock.ElapsedMilliseconds
        status = if ('conflict' -in $statuses) { 'conflict' }
            elseif ('unavailable' -in $statuses) { 'unavailable' }
            elseif ('update-required' -in $statuses) { 'update-required' }
            elseif ('up-to-date' -in $statuses) { 'up-to-date' } else { 'not-managed' }
        clientDiscovery = 'not-observed'
        roleDispatch = 'not-observed'
        executionCapabilities = 'not-observed'
    }
    $result.checks = @($checks | Select-Object check, status)
    if ($Portable) { return [pscustomobject]$result }

    $portableRecord = [pscustomobject]$result
    $result.projection = 'local'
    $result.scope = $scope
    $result.source = $source
    $result.checks = $checks.ToArray()
    $result.portable = $portableRecord
    [pscustomobject]$result
}
