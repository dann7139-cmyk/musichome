#!/usr/bin/env node
/**
 * Corre la suite de regresión y dice en UNA línea si pasó o no.
 *
 * Por qué existe: la suite avisa que todo salió bien lanzando una excepción
 * con un mensaje larguísimo (es a propósito, así se revierte la transacción).
 * En la terminal eso sale en rojo y llena la pantalla, y parece un error
 * aunque todo esté bien — imposible de leer de un vistazo (2026-12-26).
 *
 *   node scripts/probar.cjs
 */
const { exec } = require('child_process');

// Por defecto la suite completa; se puede pasar otro archivo para probar algo
// suelto:  node scripts/probar.cjs sql/otra_prueba.sql
const ARCHIVO = process.argv[2] || 'sql/602_regression_suite_notifications_referrals.sql';
const verde = (t) => `\x1b[32m${t}\x1b[0m`;
const rojo  = (t) => `\x1b[31m${t}\x1b[0m`;
const gris  = (t) => `\x1b[90m${t}\x1b[0m`;

// El nombre del archivo, no un número fijo: decía "las 44 pruebas" aunque se
// le pasara otro archivo con otra cantidad, y eso confunde (2026-12-27).
const comoSeLlama = ARCHIVO.split(/[/\\]/).pop();
console.log(gris(`Corriendo ${comoSeLlama}… (tarda ~30 s, no modifica nada)`));

// Se usa `exec` con un comando ya armado, no `execFile` con argumentos:
// en Windows lanzar el .cmd de npx directo revienta con EINVAL, y pasarle
// argumentos sueltos con shell:true saca un aviso de obsolescencia de Node.
// La ruta es fija y del propio repo, no viene de fuera.
exec(
  `npx supabase db query --linked --file "${ARCHIVO}"`,
  { maxBuffer: 20 * 1024 * 1024 },
  (_err, stdout, stderr) => {
    const salida = `${stdout}\n${stderr}`;

    if (salida.includes('TODO PASÓ') || salida.includes('TODO PAS')) {
      // El `\s*` tolera "(11/11 )" con espacio — sin él, el conteo no se
      // reconocía y caía en un número fijo que MENTÍA: decía 44/44 aunque
      // hubieran corrido 11 (2026-12-27). Si no se puede leer el conteo se
      // dice "todas", nunca un número inventado.
      const n = salida.match(/\(\s*(\d+\s*\/\s*\d+)\s*\)/);
      const cuantas = n ? n[1].replace(/\s+/g, '') : 'todas las';
      console.log(verde(`\n  ✅ TODO BIEN — pasaron las ${cuantas} pruebas\n`));
      process.exit(0);
    }

    // Falló de verdad: se muestra SOLO el renglón que importa.
    const fallo =
      salida.match(/REGRESIÓN:[^"\\]+/) ||
      salida.match(/ERROR:\s+[^"\\]+/);

    console.log(rojo('\n  ❌ ALGO SE ROMPIÓ\n'));
    console.log('  ' + (fallo ? fallo[0].trim() : 'No se pudo leer el motivo.'));
    console.log(gris('\n  (para ver todo el detalle: npx supabase db query --linked --file ' + ARCHIVO + ')\n'));
    process.exit(1);
  },
);
