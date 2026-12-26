# Plan de QA — ⚠️ NO es autorevertible

`553_qa_plan_extra_hours_fixes.sql` esta **separado a proposito** de las pruebas
autorevertibles.

**Tiene 8 bloques `BEGIN;`/`COMMIT;`: SI deja cambios persistentes.**

La auditoria registra que "nunca se ejecuto como archivo unico". Mezclarlo con
`qa-autorevertible/` seria el error mas peligroso de esta clasificacion.
