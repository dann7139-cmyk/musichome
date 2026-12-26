// Copia dentro de web/ los modulos que el panel comparte con la app movil.
//
// POR QUE EXISTE ESTO
// El despliegue a Vercel sube UNICAMENTE la carpeta web/ (historial real: todos
// los despliegues que han funcionado se hicieron con `vercel` desde web/, y el
// proyecto no tiene rootDirectory configurado). Por eso un import que sale de
// web/ hacia arriba, como `../../../../shared/adminCalendar`, compila en local
// y falla en Vercel con "Module not found": esos archivos nunca se suben.
//
// La fuente canonica sigue siendo la raiz del repositorio, porque la app movil
// la necesita ahi: su empaquetado excluye web/ por completo (.easignore), asi
// que mover los modulos a web/ romperia la app. Lo que se versiona aqui es una
// COPIA GENERADA, y `--check` falla si se desincroniza.
//
//   node scripts/sync-shared.mjs            regenera las copias
//   node scripts/sync-shared.mjs --check    solo verifica, no escribe
//
// Si cambias shared/ o las claves adminCalendarScreen de i18n, corre esto y
// comitea el resultado junto con el cambio.

import { readFileSync, writeFileSync, mkdirSync, existsSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const webDir = dirname(dirname(fileURLToPath(import.meta.url)));
const repoRoot = dirname(webDir);
const outDir = join(webDir, 'src', 'shared');

const banner = (source) =>
  `// ARCHIVO GENERADO — NO EDITAR A MANO.\n` +
  `// Fuente canonica: ${source}\n` +
  `// Regenerar con:   npm run sync:shared   (desde web/)\n` +
  `// El porque de la copia esta en web/scripts/sync-shared.mjs\n\n`;

/** Los modulos TypeScript se copian tal cual, con una cabecera delante. */
const tsCopies = ['adminCalendar.ts', 'useAdminCalendar.ts', 'adminDeposits.ts', 'TeamPanel.tsx'].map((file) => ({
  target: join(outDir, file),
  build: () =>
    banner(`shared/${file}`) +
    readFileSync(join(repoRoot, 'shared', file), 'utf8').replace(/^﻿/, ''),
}));

/**
 * De i18n solo viaja la rama adminCalendarScreen. El panel no usa ninguna otra,
 * y copiar los dos archivos completos meteria miles de claves de la app movil
 * en el paquete del navegador sin que nadie las lea.
 */
const i18nCopy = {
  target: join(outDir, 'adminCalendarI18n.json'),
  build: () => {
    const pick = (lang) => {
      const raw = JSON.parse(
        readFileSync(join(repoRoot, 'src', 'i18n', 'locales', `${lang}.json`), 'utf8'),
      );
      const branch = raw.adminCalendarScreen;
      if (!branch || typeof branch !== 'object') {
        throw new Error(`Falta la rama adminCalendarScreen en src/i18n/locales/${lang}.json`);
      }
      return branch;
    };
    const es = pick('es');
    const en = pick('en');
    const keys = (o, p = '') =>
      Object.entries(o).flatMap(([k, v]) =>
        v && typeof v === 'object' ? keys(v, `${p}${k}.`) : [`${p}${k}`],
      );
    const inEs = keys(es).sort();
    const inEn = keys(en).sort();
    if (inEs.join('\n') !== inEn.join('\n')) {
      const only = (a, b) => a.filter((k) => !b.includes(k));
      throw new Error(
        `adminCalendarScreen no tiene paridad es/en. Solo en es: ${only(inEs, inEn).join(', ') || '—'}. Solo en en: ${only(inEn, inEs).join(', ') || '—'}.`,
      );
    }
    return (
      JSON.stringify(
        {
          __generated__: 'Rama adminCalendarScreen de src/i18n/locales/*.json. Regenerar con: npm run sync:shared',
          es,
          en,
        },
        null,
        2,
      ) + '\n'
    );
  },
};

const files = process.argv.includes('--team-only')
  ? tsCopies.filter(file => file.target.endsWith('TeamPanel.tsx'))
  : [...tsCopies, i18nCopy];
const check = process.argv.includes('--check');

mkdirSync(outDir, { recursive: true });

let stale = 0;
for (const { target, build } of files) {
  const expected = build();
  const current = existsSync(target) ? readFileSync(target, 'utf8') : null;
  const rel = target.slice(webDir.length + 1).replace(/\\/g, '/');

  if (current === expected) {
    console.log(`  al dia   ${rel}`);
    continue;
  }
  stale += 1;
  if (check) {
    console.error(`  DESFASADO ${rel}${current === null ? ' (no existe)' : ''}`);
  } else {
    writeFileSync(target, expected);
    console.log(`  escrito  ${rel}`);
  }
}

if (check && stale > 0) {
  console.error(
    `\n${stale} copia(s) compartida(s) fuera de sincronia. Corre: npm run sync:shared`,
  );
  process.exit(1);
}
console.log(check ? '\nCopias compartidas al dia.' : '\nListo.');
