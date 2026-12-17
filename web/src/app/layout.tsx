import type { Metadata } from "next";
import "./globals.css";
import { AuthProvider } from "@/context/AuthContext";
import BackgroundEffect from "@/components/BackgroundEffect";
import PageViewTracker from "@/components/PageViewTracker";

export const metadata: Metadata = {
  title:       "DARICEFY — Contrata grupos en minutos",
  description: "Encuentra el mejor grupo para tu evento con DARICEFY. Música en vivo, bandas, DJs y más en toda México.",
  keywords:    "grupos musicales, música en vivo, contratar grupo, eventos, DARICEFY",
  openGraph: {
    title:       "DARICEFY — Contrata grupos en minutos",
    description: "Encuentra el mejor grupo para tu evento.",
    type:        "website",
    locale:      "es_MX",
    siteName:    "DARICEFY",
  },
};

// Script de pre-pintado del modo día del panel de admin. Corre ANTES del
// primer pintado, así el panel nace ya en claro en vez de parpadear de
// oscuro a claro al hidratar (la ruta /dashboard/admin es estática, su HTML
// siempre sale oscuro). Coloca un atributo en <html> que React nunca
// renderiza, por eso no genera discordancia de hidratación; aun así el
// <html> lleva suppressHydrationWarning como medida de respaldo.
//
// Solo actúa DENTRO del panel: el atributo vive en <html>, que es común a
// todo el sitio, así que sin esta comprobación de ruta un admin con el modo
// día guardado se encontraría la portada, el login y el resto de páginas
// públicas en claro, que nunca pidieron ese tema.
//
// El try/catch cubre los navegadores que bloquean el almacenamiento del
// sitio, donde `localStorage` lanza al leerse.
const THEME_BOOTSTRAP = `try{var p=location.pathname;if((p==='/dashboard/admin'||p.indexOf('/dashboard/admin/')===0)&&localStorage.getItem('daricefy-admin-theme')==='light'){document.documentElement.setAttribute('data-admin-theme','light')}}catch(e){}`;

export default function RootLayout({ children }: { children: React.ReactNode }) {
  return (
    <html lang="es" suppressHydrationWarning>
      {/* `--body-bg` deja que el modo día cambie el fondo sin quitar el
          valor en línea: el literal sigue siendo el respaldo inmediato, así
          que no se reintroduce ningún destello blanco en el resto del sitio. */}
      <body style={{ background: "var(--body-bg, #040404)" }}>
        <script dangerouslySetInnerHTML={{ __html: THEME_BOOTSTRAP }} />

        {/* Global rising-lights background — visible in ALL pages */}
        <BackgroundEffect />
        <PageViewTracker />

        {/* Page content sits on top of background (z-10+) */}
        <div style={{ position: "relative", zIndex: 1 }}>
          <AuthProvider>{children}</AuthProvider>
        </div>
      </body>
    </html>
  );
}
