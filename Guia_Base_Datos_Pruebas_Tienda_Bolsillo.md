# Guía para levantar y probar la base de datos de Tienda Bolsillo

## Objetivo

Crear en Windows un entorno PostgreSQL local y aislado usando los archivos del repositorio `PasanteUno/tienda-bolsillo-backend`. Este procedimiento no necesita acceso a la base de producción y no debe utilizar credenciales reales.

## Archivos que ya contiene el repositorio

- `database/schema/tienda_bolsillo_backup.dump`: respaldo PostgreSQL de aproximadamente 6,7 MB, actualizado hasta la migración 036.
- `database/migrations/`: migraciones posteriores. Actualmente existen migraciones hasta la 115.
- `database/seeders/`: datos iniciales de ubicaciones, bancos, categorías y parámetros.
- `test/db-tests/create_test_users.sql`: crea dos usuarios locales de prueba.
- `test/db-tests/test_db_connection.py`: comprueba conexión y permisos CRUD.
- `src/backend/tdservice/tests/test_local_subscriptions_postgres.py`: prueba de integración PostgreSQL aislada.

## Requisitos para Windows

1. Windows 10 u 11 de 64 bits.
2. Docker Desktop con el motor iniciado.
3. Git o GitHub Desktop para descargar el repositorio privado.
4. PowerShell 5.1 o superior.
5. Python 3.12 y `uv` solamente para ejecutar las pruebas del backend.
6. Node.js 24 y pnpm 12.10.1 solamente para ejecutar las pruebas del frontend.

No es necesario instalar PostgreSQL en Windows: el servidor y sus herramientas se ejecutan dentro de Docker.

## Preparar el repositorio

Clonar o descargar el repositorio privado:

```powershell
git clone https://github.com/PasanteUno/tienda-bolsillo-backend.git
cd tienda-bolsillo-backend
```

Copiar `Levantar-Base-Pruebas.ps1` en la raíz del repositorio. Debe quedar al mismo nivel que las carpetas `database`, `src` y `test`.

Verificar que exista el respaldo:

```powershell
Test-Path .\database\schema\tienda_bolsillo_backup.dump
```

Debe devolver `True`.

## Levantar la base local

Abrir PowerShell en la raíz del repositorio y ejecutar:

```powershell
Set-ExecutionPolicy -Scope Process Bypass
.\Levantar-Base-Pruebas.ps1 -Reset
```

El proceso realiza estas acciones:

1. Elimina únicamente el contenedor local anterior llamado `tienda-bolsillo-postgres-test`.
2. Crea la red Docker `tienda-bolsillo-test`.
3. Levanta PostgreSQL 16 enlazado solo a `127.0.0.1:5432`.
4. Restaura el respaldo hasta la migración 036.
5. Aplica en orden todas las migraciones 037–115.
6. Crea los usuarios de prueba.
7. Ejecuta comprobaciones de estructura, lectura, escritura y eliminación.

### Conexión local

| Campo | Valor |
|---|---|
| Host | `127.0.0.1` |
| Puerto | `5432` |
| Base | `mi_app_db` |
| Usuario | `admin` |
| Contraseña | `PostgresSecure123!` |

Estas credenciales son exclusivamente locales y no deben reutilizarse en otros entornos.

### Usuarios funcionales de prueba

| Usuario | Contraseña | Rol |
|---|---|---|
| `cliente@test.local` | `Test1234!` | Cliente final N1 aprobado |
| `proveedor@test.local` | `Test1234!` | Proveedor con local en Cuenca |

## Verificación manual

Estado del contenedor:

```powershell
docker ps --filter "name=tienda-bolsillo-postgres-test"
```

Consultar tablas:

```powershell
docker exec tienda-bolsillo-postgres-test psql -U admin -d mi_app_db -c "SELECT COUNT(*) AS tablas FROM information_schema.tables WHERE table_schema='public';"
```

Consultar usuarios de prueba:

```powershell
docker exec tienda-bolsillo-postgres-test psql -U admin -d mi_app_db -c "SELECT id,email,estado FROM usuarios WHERE email LIKE '%@test.local';"
```

## Ejecutar la prueba de conexión y permisos

Desde la raíz del backend:

```powershell
py -3.12 -m venv .venv-dbtest
.\.venv-dbtest\Scripts\Activate.ps1
python -m pip install -r .\test\db-tests\requirements.txt

$env:DB_HOST = "127.0.0.1"
$env:DB_PORT = "5432"
$env:DB_NAME = "mi_app_db"
$env:DB_USER = "admin"
$env:DB_PASSWORD = "PostgresSecure123!"

python .\test\db-tests\test_db_connection.py
```

La prueba crea, consulta y elimina únicamente la tabla temporal `test_permisos`. Nunca debe ejecutarse apuntando a producción.

## Ejecutar la integración PostgreSQL del backend

Esta prueba crea un esquema aleatorio `tb_bonus_*`, ejecuta sus casos y elimina ese esquema al terminar.

```powershell
cd .\src\backend\tdservice
uv sync
$env:TEST_POSTGRES_URL = "postgresql+psycopg://admin:PostgresSecure123!@127.0.0.1:5432/mi_app_db"
uv run python -m unittest .\tests\test_local_subscriptions_postgres.py -v
```

También se puede validar la contraseña del registro sin utilizar la base:

```powershell
uv run python -m unittest .\tests\test_signup_password.py -v
```

## Ejecutar pruebas del frontend

En el repositorio `PasanteUno/tiendabolsillo-frontend`:

```powershell
corepack enable
corepack prepare pnpm@12.10.1 --activate
pnpm install --frozen-lockfile
pnpm test
pnpm typecheck
pnpm build
```

Estas pruebas validan componentes, flujos y contratos simulados. Para pruebas de extremo a extremo contra la base se necesita levantar también la API FastAPI con las variables locales.

## Variables para levantar la API local

Desde `src/backend/tdservice`:

```powershell
$env:DB_HOST = "127.0.0.1"
$env:DB_PORT = "5432"
$env:DB_NAME = "mi_app_db"
$env:DB_USER = "admin"
$env:DB_PASSWORD = "PostgresSecure123!"
$env:JWT_SECRET_KEY = "clave-local-de-pruebas-no-usar-en-produccion-123456"
$env:ENVIRONMENT = "local"
$env:CORS_ALLOWED_ORIGINS = "http://localhost:3000"

uv run uvicorn tdservice:app --host 127.0.0.1 --port 8082 --workers 1
```

Algunas funciones externas pueden quedar deshabilitadas si no se configuran Deuna, correo, Firebase, Google Maps, Agora o Redis. Esto no impide probar las operaciones PostgreSQL básicas.

## Detener o reconstruir el entorno

Detener y eliminar solamente el entorno local de pruebas:

```powershell
.\Levantar-Base-Pruebas.ps1 -Stop
```

Reconstruir desde cero:

```powershell
.\Levantar-Base-Pruebas.ps1 -Reset
```

## Qué se puede certificar sin producción

- Restauración del esquema.
- Aplicación ordenada de las migraciones.
- Restricciones, claves foráneas e índices.
- Operaciones CRUD y permisos del usuario local.
- Registro y consultas mediante la API local.
- Suscripciones, historial de pagos simulado y concurrencia cubierta por la prueba local.
- Contratos frontend–backend utilizando datos de prueba.

## Qué no se puede certificar sin acceso al entorno real

- Integridad y calidad de los datos actuales de producción.
- Rendimiento con el volumen real.
- Permisos, red, respaldos y recuperación del servidor real.
- Pagos reales con Deuna.
- Correo, Firebase, Google Maps y Agora con credenciales reales.
- Diferencias no documentadas entre el respaldo del repositorio y producción.

## Precaución con el respaldo

Antes de compartir el archivo `tienda_bolsillo_backup.dump`, se debe confirmar que no contenga información personal o productiva. Para trabajo del equipo conviene mantener un respaldo anonimizado o generar datos sintéticos.

