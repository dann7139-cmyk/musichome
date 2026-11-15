"use client";

/**
 * Botón de modo día/noche del panel de admin — petición real 2026-09-23:
 * "ponle un botón por si quiero cambiar a día... ahora se ve oscuro, pero
 * si lo cambio a día será blanco, nomás que las letras cambien a negras
 * para que se vean bien". El padre (page.tsx) es dueño del estado y de
 * `localStorage` — este componente solo dibuja el botón.
 */
export default function ThemeToggle({ theme, onToggle }: { theme: "dark" | "light"; onToggle: () => void }) {
  return (
    <button
      onClick={onToggle}
      title={theme === "dark" ? "Cambiar a modo día" : "Cambiar a modo noche"}
      className="flex items-center gap-1.5 rounded-full border border-brand-border bg-brand-card2 px-3 py-1.5 text-xs font-medium text-brand-muted transition-colors hover:border-brand-green/40 hover:text-brand-text"
    >
      <span>{theme === "dark" ? "☀️" : "🌙"}</span>
      <span>{theme === "dark" ? "Modo día" : "Modo noche"}</span>
    </button>
  );
}
