# Pruebas autorevertibles

Los 4 archivos de esta carpeta (`536`, `537`, `540`, `555`) **no dejan cambios**.

Mecanismo verificado por contenido: cada uno corre su bateria y termina con
`RAISE EXCEPTION` devolviendo su informe. Eso **aborta la transaccion implicita** y
deshace todo lo que escribio. **Ninguno contiene `COMMIT;`** — comprobado: 0 `BEGIN;`
y 0 `COMMIT;` en los cuatro.

Si alguien los ejecuta por error, no ocurre nada. Son la unica categoria donde la
confusion es inocua por diseno.
