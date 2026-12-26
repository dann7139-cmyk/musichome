# ⛔ NADA DE ESTA CARPETA SE EJECUTA

Todos los archivos de `docs/historico_sql_recuperado/` **ya están aplicados en
producción**. Esto es **historial auditable**, no una cola de migraciones.

La carpeta activa sigue siendo **`sql/`**, y **no recibió ningún archivo de esta
recuperación**.

## Si buscas qué ejecutar

No es aquí. Ve a `sql/`.

## Si buscas entender qué se aplicó y cuándo

Abre **`INDICE.md`**: 85 filas con carpeta, si es ejecutable, tamaño, SHA-256,
estado de verificación contra producción y vigencia.

## Las siete categorías

| Carpeta | N.º | Qué es |
|---|---|---|
| `aplicado/` | 56 | Migraciones de esquema ya vivas en producción |
| `rollback/` | 17 | **Solo emergencia deliberada.** Ninguno se ha ejecutado nunca |
| `qa-autorevertible/` | 4 | Pruebas que devuelven su informe como excepción y no dejan cambios |
| `qa-plan/` | 1 | **`553` — NO es autorevertible: sí deja cambios** |
| `backfill-aplicado/` | 1 | **`548` — ya aplicado abril 2026, NO repetible** |
| `datos-catalogo/` | 4 | Datos y catálogo, sin objetos de esquema |
| `documentacion/` | 2 | Documentos, no SQL ejecutable |

## Lo que esta recuperación NO resolvió

**5 piezas siguen ausentes** y solo existen en producción: los cuatro RPC del
flujo express y el `CREATE TRIGGER` de `trigger_calculate_commission`. Ver la
sección «AUSENTE» de `INDICE.md`.

**No edites ningún archivo de esta carpeta.** Su valor depende de que sean byte a
byte los originales: añadir aunque sea un comentario invalida su SHA-256 y rompe
la cadena de evidencia.
