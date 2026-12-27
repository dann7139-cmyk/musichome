/** @type {import('next').NextConfig} */

// ── Encabezados de seguridad ────────────────────────────────────────────────
// Antes el sitio solo mandaba HSTS (que lo pone Vercel solo). Faltaban los
// que impiden ataques comunes contra una web (revisado 2026-12-27).
//
// No se pone Content-Security-Policy todavia a proposito: mal escrita rompe
// el sitio entero (fuentes, imagenes de Supabase, scripts de Next) y necesita
// probarse en modo "solo reportar" antes de activarla. Los de aqui son los
// que se pueden poner sin riesgo y tapan lo mas comun.
const securityHeaders = [
  {
    // Clickjacking: impide que alguien meta daricefy.com dentro de un iframe
    // en SU sitio, le ponga botones encima y te robe los clics — con tu
    // sesion ya iniciada. Es el ataque clasico contra un panel de admin.
    key: 'X-Frame-Options',
    value: 'DENY',
  },
  {
    // Evita que el navegador "adivine" el tipo de un archivo. Sin esto, algo
    // subido como imagen pero que en realidad es un script podria llegar a
    // ejecutarse.
    key: 'X-Content-Type-Options',
    value: 'nosniff',
  },
  {
    // Al salir del sitio no se manda la direccion completa de donde venias.
    // Importa porque las URLs del panel llevan ids de reservas y grupos.
    key: 'Referrer-Policy',
    value: 'strict-origin-when-cross-origin',
  },
  {
    // La web NO usa camara, microfono ni ubicacion (verificado). Se apagan:
    // si algun dia se cuela un script ajeno, tampoco podra pedirlas.
    key: 'Permissions-Policy',
    value: 'camera=(), microphone=(), geolocation=(), payment=()',
  },
];

const nextConfig = {
  images: {
    remotePatterns: [
      {
        protocol: "https",
        hostname: "sqgzyipqpewzbnfrtdqk.supabase.co",
        pathname: "/storage/v1/object/public/**",
      },
    ],
  },
  async headers() {
    return [{ source: '/:path*', headers: securityHeaders }];
  },
};

export default nextConfig;
