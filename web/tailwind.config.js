/** @type {import('tailwindcss').Config} */
module.exports = {
  content: [
    "./src/pages/**/*.{js,ts,jsx,tsx,mdx}",
    "./src/components/**/*.{js,ts,jsx,tsx,mdx}",
    "./src/app/**/*.{js,ts,jsx,tsx,mdx}",
  ],
  theme: {
    extend: {
      colors: {
        // Modo día/noche (2026-09-23) — cada valor lee una variable CSS
        // (definida en globals.css :root / [data-theme="light"]) en vez de
        // un hex fijo, así CUALQUIER clase `bg-brand-*`/`text-brand-*`/
        // `border-brand-*` ya existente responde sola al toggle sin tener
        // que tocar los ~25 archivos que las usan.
        //
        // La forma `rgb(var(--x) / <alpha-value>)` es obligatoria: con un
        // `var(--x)` pelado, Tailwind 3.4 no puede descomponer el color en
        // canales y los modificadores de opacidad (bg-brand-green/10,
        // border-brand-green/40, shadow-brand-green/20…) NO generaban regla
        // alguna — 97 ocurrencias en 22 archivos quedaban sin pintar.
        // Por eso las variables de globals.css guardan canales sueltos.
        brand: {
          bg:     "rgb(var(--bg) / <alpha-value>)",
          card:   "rgb(var(--card) / <alpha-value>)",
          card2:  "rgb(var(--card2) / <alpha-value>)",
          border: "rgb(var(--border) / <alpha-value>)",
          green:  "rgb(var(--green) / <alpha-value>)",
          green2: "rgb(var(--green2) / <alpha-value>)",
          muted:  "rgb(var(--muted) / <alpha-value>)",
          text:   "rgb(var(--text) / <alpha-value>)",
        },
      },
      fontFamily: {
        sans: ["Inter", "system-ui", "sans-serif"],
      },
    },
  },
  plugins: [],
};
