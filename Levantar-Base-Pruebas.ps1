[CmdletBinding()]
param(
    [switch]$Reset,
    [switch]$Stop,
    [switch]$SkipTestUsers
)

$ErrorActionPreference = "Stop"

$RepoRoot = $PSScriptRoot
$DumpPath = Join-Path $RepoRoot "database\schema\tienda_bolsillo_backup.dump"
$MigrationsPath = Join-Path $RepoRoot "database\migrations"
$TestUsersPath = Join-Path $RepoRoot "test\db-tests\create_test_users.sql"

$Container = "tienda-bolsillo-postgres-test"
$Network = "tienda-bolsillo-test"
$DbName = "mi_app_db"
$DbUser = "admin"
$DbPassword = "PostgresSecure123!"
$DumpHasta = 36

function Invoke-Docker {
    param([Parameter(ValueFromRemainingArguments = $true)][string[]]$Arguments)
    & docker @Arguments
    if ($LASTEXITCODE -ne 0) {
        throw "Docker terminó con código $LASTEXITCODE: docker $($Arguments -join ' ')"
    }
}

function Test-ContainerExists {
    $value = & docker ps -a --filter "name=^/$Container$" --format "{{.Names}}"
    return $value -eq $Container
}

function Remove-TestEnvironment {
    Write-Host "Eliminando únicamente el entorno Docker local de Tienda Bolsillo..." -ForegroundColor Yellow
    & docker rm -f $Container 2>$null | Out-Null
    & docker network rm $Network 2>$null | Out-Null
}

if (-not (Get-Command docker -ErrorAction SilentlyContinue)) {
    throw "Docker no está instalado o no está disponible en PATH. Instala e inicia Docker Desktop."
}

& docker info *> $null
if ($LASTEXITCODE -ne 0) {
    throw "Docker Desktop está instalado, pero el motor no está iniciado."
}

if ($Stop) {
    Remove-TestEnvironment
    Write-Host "Entorno local detenido y eliminado." -ForegroundColor Green
    exit 0
}

if (-not (Test-Path $DumpPath)) {
    throw "No se encontró el respaldo: $DumpPath"
}
if (-not (Test-Path $MigrationsPath)) {
    throw "No se encontró la carpeta de migraciones: $MigrationsPath"
}
if (-not $SkipTestUsers -and -not (Test-Path $TestUsersPath)) {
    throw "No se encontró el script de usuarios de prueba: $TestUsersPath"
}

if ($Reset) {
    Remove-TestEnvironment
}
elseif (Test-ContainerExists) {
    throw "El contenedor $Container ya existe. Usa -Reset para reconstruir o -Stop para eliminarlo."
}

try {
    $networkExists = & docker network ls --filter "name=^$Network$" --format "{{.Name}}"
    if ($networkExists -ne $Network) {
        Invoke-Docker network create $Network | Out-Null
    }

    Write-Host "Levantando PostgreSQL 16 en 127.0.0.1:5432..." -ForegroundColor Cyan
    Invoke-Docker run `
        --name $Container `
        --network $Network `
        -e "POSTGRES_USER=$DbUser" `
        -e "POSTGRES_PASSWORD=$DbPassword" `
        -e "POSTGRES_DB=$DbName" `
        -p "127.0.0.1:5432:5432" `
        -d postgres:16.11-alpine3.23 | Out-Null

    Write-Host "Esperando a PostgreSQL..." -NoNewline
    $ready = $false
    for ($i = 0; $i -lt 60; $i++) {
        & docker exec $Container pg_isready -U $DbUser -d $DbName *> $null
        if ($LASTEXITCODE -eq 0) {
            $ready = $true
            break
        }
        Write-Host "." -NoNewline
        Start-Sleep -Seconds 1
    }
    Write-Host ""
    if (-not $ready) {
        throw "PostgreSQL no respondió en 60 segundos."
    }

    Write-Host "Restaurando el respaldo hasta la migración 036..." -ForegroundColor Cyan
    Invoke-Docker cp $DumpPath "${Container}:/tmp/tienda_bolsillo_backup.dump"

    # El dump puede incluir un SET de PostgreSQL 17 que PostgreSQL 16 no reconoce.
    # Se permite ese aviso y luego se verifica la estructura restaurada.
    & docker exec -e "PGPASSWORD=$DbPassword" $Container pg_restore `
        -U $DbUser -d $DbName --no-owner --no-privileges `
        /tmp/tienda_bolsillo_backup.dump

    $hasRoles = & docker exec -e "PGPASSWORD=$DbPassword" $Container psql `
        -U $DbUser -d $DbName -At `
        -c "SELECT to_regclass('public.usuarios_roles');"
    if ($hasRoles -notmatch "usuarios_roles") {
        throw "El respaldo no restauró la estructura esperada hasta la migración 036."
    }

    $already37 = & docker exec -e "PGPASSWORD=$DbPassword" $Container psql `
        -U $DbUser -d $DbName -At `
        -c "SELECT COUNT(*) FROM information_schema.columns WHERE table_schema='public' AND table_name='ofertas' AND column_name='acepta_pago_local';"
    if ([int]$already37 -gt 0) {
        throw "El respaldo ya contiene la migración 037 o posterior. Revisa DumpHasta antes de continuar."
    }

    Write-Host "Aplicando migraciones posteriores a la 036..." -ForegroundColor Cyan
    $applied = 0
    $migrationFiles = Get-ChildItem $MigrationsPath -Filter "*.sql" | Sort-Object Name
    foreach ($file in $migrationFiles) {
        if ($file.Name -notmatch '^(\d+)_') {
            Write-Warning "Se omite archivo sin prefijo numérico: $($file.Name)"
            continue
        }
        $number = [int]$Matches[1]
        if ($number -le $DumpHasta) {
            continue
        }

        $containerFile = "/tmp/$($file.Name)"
        Invoke-Docker cp $file.FullName "${Container}:$containerFile"
        Invoke-Docker exec -e "PGPASSWORD=$DbPassword" $Container psql `
            -U $DbUser -d $DbName -v ON_ERROR_STOP=1 -f $containerFile | Out-Null
        $applied++
        Write-Host "  OK $($file.Name)"
    }

    if (-not $SkipTestUsers) {
        Write-Host "Creando usuarios funcionales de prueba..." -ForegroundColor Cyan
        Invoke-Docker cp $TestUsersPath "${Container}:/tmp/create_test_users.sql"
        Invoke-Docker exec -e "PGPASSWORD=$DbPassword" $Container psql `
            -U $DbUser -d $DbName -v ON_ERROR_STOP=1 `
            -f /tmp/create_test_users.sql | Out-Null
    }

    Write-Host "Ejecutando prueba CRUD aislada..." -ForegroundColor Cyan
    $smokeSql = @"
BEGIN;
DROP TABLE IF EXISTS test_permisos;
CREATE TABLE test_permisos(id SERIAL PRIMARY KEY, nombre VARCHAR(100) NOT NULL);
INSERT INTO test_permisos(nombre) VALUES ('Luis'),('Ana');
DO `$`$
BEGIN
  IF (SELECT COUNT(*) FROM test_permisos) <> 2 THEN
    RAISE EXCEPTION 'La prueba CRUD no insertó dos registros';
  END IF;
END
`$`$;
DELETE FROM test_permisos WHERE nombre='Luis';
DROP TABLE test_permisos;
COMMIT;
"@
    $SmokePath = Join-Path ([System.IO.Path]::GetTempPath()) "tienda_bolsillo_smoke.sql"
    [System.IO.File]::WriteAllText($SmokePath, $smokeSql, [System.Text.UTF8Encoding]::new($false))
    try {
        Invoke-Docker cp $SmokePath "${Container}:/tmp/smoke.sql"
        Invoke-Docker exec -e "PGPASSWORD=$DbPassword" $Container psql `
            -U $DbUser -d $DbName -v ON_ERROR_STOP=1 -f /tmp/smoke.sql | Out-Null
    }
    finally {
        Remove-Item $SmokePath -ErrorAction SilentlyContinue
    }

    $tableCount = & docker exec -e "PGPASSWORD=$DbPassword" $Container psql `
        -U $DbUser -d $DbName -At `
        -c "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema='public';"

    Write-Host ""
    Write-Host "Base local lista correctamente." -ForegroundColor Green
    Write-Host "Migraciones aplicadas: $applied"
    Write-Host "Tablas públicas detectadas: $tableCount"
    Write-Host "Host: 127.0.0.1"
    Write-Host "Puerto: 5432"
    Write-Host "Base: $DbName"
    Write-Host "Usuario: $DbUser"
    Write-Host "Contraseña local: $DbPassword"
    if (-not $SkipTestUsers) {
        Write-Host "Cliente: cliente@test.local / Test1234!"
        Write-Host "Proveedor: proveedor@test.local / Test1234!"
    }
    Write-Host ""
    Write-Host "Para eliminar el entorno: .\Levantar-Base-Pruebas.ps1 -Stop"
}
catch {
    Write-Error $_
    Write-Host "La preparación falló. Se conservará el contenedor para revisar los logs." -ForegroundColor Yellow
    Write-Host "Logs: docker logs $Container"
    Write-Host "Eliminar y reintentar: .\Levantar-Base-Pruebas.ps1 -Reset"
    exit 1
}
