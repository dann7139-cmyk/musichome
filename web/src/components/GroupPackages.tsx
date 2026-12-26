"use client";

/* eslint-disable @next/next/no-img-element */
// Se usa <img> y no next/image a propósito: las fotos vienen de dominios que
// cambian (storage de Supabase y, en las cuentas de prueba, Unsplash) y el
// optimizador de Next exige declarar cada dominio en next.config. Una foto que
// no carga por configuración se ve igual que un proveedor sin fotos.

import { useState } from "react";

export interface PublicPackage {
  slot:             string;
  name:             string;
  includes_text:    string | null;
  includes_alcohol: boolean;
  currency:         string;
  /** Precio YA con la comisión aplicada. null = por cotizar. */
  price:            number | null;
  photos:           string[];
  video:            string | null;
}

const money = (n: number, cur: string) =>
  "$" + Number(n).toLocaleString("es-MX", { maximumFractionDigits: 0 }) + " " + cur;

// Los paquetes los trae la página (una sola llamada a group_packages_public,
// sql/799), porque la tarjeta de precio de la derecha también los necesita:
// un proveedor de paquetes no debe anunciar el "precio base" suelto.
export default function GroupPackages({
  rows,
  bar,
  onContratar,
}: {
  rows: PublicPackage[];
  /** El proveedor vende bebida: se aclara cuando un paquete no la incluye. */
  bar?: boolean;
  onContratar: (elegidos: PublicPackage[], total: number) => void;
}) {
  const [detalle, setDetalle] = useState<PublicPackage | null>(null);
  const [foto, setFoto] = useState(0);
  const [marcados, setMarcados] = useState<string[]>([]);

  if (rows.length === 0) return null;

  const elegidos = rows.filter((p) => marcados.includes(p.slot));
  const total = elegidos.reduce((s, p) => s + Number(p.price ?? 0), 0);
  const sinPrecio = elegidos.some((p) => p.price == null);
  const moneda = rows[0]?.currency ?? "MXN";

  const alternar = (p: PublicPackage) =>
    setMarcados((prev) =>
      prev.includes(p.slot) ? prev.filter((s) => s !== p.slot) : [...prev, p.slot],
    );

  const abrir = (p: PublicPackage) => {
    setFoto(0);
    setDetalle(p);
  };

  const precioDe = (p: PublicPackage) =>
    p.price == null ? "Por cotizar" : money(p.price, p.currency);

  return (
    <div className="mb-9 border-t border-brand-border pt-8">
      <h2 className="mb-1 text-lg font-bold text-white">
        Paquetes <span className="font-normal text-brand-muted">({rows.length})</span>
      </h2>
      <p className="mb-4 text-sm text-brand-muted">
        Toca la foto para ver el paquete; toca abajo para elegirlo.
        {rows.length > 1 && " Puedes elegir los que quieras: se suman."}
      </p>

      {/* Tarjetas chicas, todas del mismo tamaño y con la foto arriba — el
          mismo acomodo que en la app. */}
      <div className="grid grid-cols-3 gap-2 sm:grid-cols-4 sm:gap-3">
        {rows.map((p) => {
          const activo = marcados.includes(p.slot);
          return (
            <div
              key={p.slot}
              className={`flex flex-col overflow-hidden rounded-2xl border bg-brand-card transition-colors ${
                activo ? "border-brand-green" : "border-brand-border"
              }`}
            >
              <button
                type="button"
                onClick={() => abrir(p)}
                aria-label={`Ver ${p.name}`}
                className="relative block aspect-square w-full bg-brand-card2"
              >
                {p.photos[0] ? (
                  <img src={p.photos[0]} alt={p.name} className="h-full w-full object-cover" />
                ) : (
                  <span className="flex h-full w-full items-center justify-center text-2xl opacity-30">
                    🍽️
                  </span>
                )}
                <span className="absolute bottom-1.5 left-1.5 flex items-center gap-1 rounded-lg bg-black/60 px-1.5 py-0.5 text-[10px] font-semibold text-white">
                  {p.photos.length > 1 && <>📷 {p.photos.length}</>}
                  {p.video && <>▶</>}
                  Ver
                </span>
                {activo && (
                  <span className="absolute right-1.5 top-1.5 flex h-5 w-5 items-center justify-center rounded-full bg-brand-green text-[11px] font-bold text-black">
                    ✓
                  </span>
                )}
              </button>
              <button
                type="button"
                onClick={() => alternar(p)}
                aria-pressed={activo}
                /* Sin `flex-1`: en una rejilla las tarjetas se estiran a la
                   más alta y el sobrante se iba al pie, dejando un hueco
                   oscuro debajo del precio. Con el nombre a dos renglones
                   fijos todas miden igual solas. */
                className="flex min-h-[46px] flex-col gap-0.5 px-2 py-2 text-left"
              >
                <span className="line-clamp-2 min-h-[30px] text-[11.5px] font-semibold leading-tight text-white">
                  {p.name}
                </span>
                <span className="flex items-center gap-1.5">
                  <span className="flex-1 text-[12px] font-semibold text-brand-green">
                    {precioDe(p)}
                  </span>
                  <span
                    className={`flex h-[18px] w-[18px] shrink-0 items-center justify-center rounded-full text-[10px] font-bold ${
                      activo ? "bg-brand-green text-black" : "border border-brand-border"
                    }`}
                  >
                    {activo ? "✓" : ""}
                  </span>
                </span>
              </button>
            </div>
          );
        })}
      </div>

      {/* Resumen de lo elegido. El botón NO cotiza aquí: cotizar, negociar y
          pagar sigue siendo solo de la app, igual que "Contratar ahora". */}
      {elegidos.length > 0 && (
        <div className="mt-4 rounded-2xl border border-brand-green/40 bg-brand-green/10 p-4">
          <p className="text-sm text-brand-muted">
            {elegidos.length === 1 ? "1 paquete elegido" : `${elegidos.length} paquetes elegidos`}
            {" · "}
            {elegidos.map((p) => p.name).join(" + ")}
          </p>
          <p className="mt-1 text-2xl font-extrabold text-brand-green">
            {sinPrecio || total === 0 ? "Por cotizar" : money(total, moneda)}
          </p>
          <div className="mt-3 flex flex-wrap gap-2">
            <button
              type="button"
              onClick={() => setMarcados([])}
              className="min-h-11 rounded-xl border border-brand-border px-4 text-sm font-semibold text-brand-muted hover:text-white"
            >
              Cancelar
            </button>
            <button
              type="button"
              onClick={() => onContratar(elegidos, total)}
              className="min-h-11 flex-1 rounded-xl bg-brand-green px-4 text-sm font-bold text-black"
            >
              Continuar en la app
            </button>
          </div>
          <p className="mt-2 text-[11px] text-brand-muted">
            Falta el traslado, que el proveedor suma según la distancia a tu evento.
          </p>
        </div>
      )}

      {/* Detalle: fotos, video, qué incluye y precio. */}
      {detalle && (
        <div
          className="fixed inset-0 z-50 flex items-end justify-center bg-black/80 p-0 sm:items-center sm:p-4"
          onClick={() => setDetalle(null)}
        >
          <div
            onClick={(e) => e.stopPropagation()}
            className="max-h-[88vh] w-full max-w-lg overflow-y-auto rounded-t-3xl border border-brand-border bg-brand-card p-5 sm:rounded-3xl"
          >
            <div className="mb-3 flex items-start gap-3">
              <h3 className="flex-1 text-lg font-bold text-white">{detalle.name}</h3>
              <button
                type="button"
                onClick={() => setDetalle(null)}
                aria-label="Cerrar"
                className="flex h-9 w-9 items-center justify-center rounded-full border border-brand-border text-brand-muted hover:text-white"
              >
                ✕
              </button>
            </div>

            {detalle.photos.length > 0 && (
              <div className="mb-3">
                <img
                  src={detalle.photos[foto] ?? detalle.photos[0]}
                  alt={detalle.name}
                  className="aspect-[4/3] w-full rounded-2xl bg-brand-card2 object-cover"
                />
                {detalle.photos.length > 1 && (
                  <div className="mt-2 flex gap-2 overflow-x-auto">
                    {detalle.photos.map((u, i) => (
                      <button
                        key={u + i}
                        type="button"
                        onClick={() => setFoto(i)}
                        aria-label={`Foto ${i + 1}`}
                        className={`shrink-0 rounded-lg border-2 p-0.5 ${
                          i === foto ? "border-brand-green" : "border-transparent"
                        }`}
                      >
                        <img src={u} alt="" className="h-12 w-14 rounded-md object-cover" />
                      </button>
                    ))}
                  </div>
                )}
              </div>
            )}

            {detalle.video && (
              <video
                src={detalle.video}
                controls
                playsInline
                preload="metadata"
                className="mb-3 aspect-video w-full rounded-2xl bg-black"
              />
            )}

            <p className="mb-2 text-2xl font-extrabold text-brand-green">{precioDe(detalle)}</p>
            {detalle.includes_text && (
              <p className="mb-2 text-sm leading-relaxed text-white">{detalle.includes_text}</p>
            )}
            {bar && !detalle.includes_alcohol && (
              <p className="mb-2 text-sm text-brand-muted">Tú pones las bebidas.</p>
            )}
            <p className="mb-4 text-xs text-brand-muted">
              Disponibilidad y traslado por confirmar.
            </p>

            <button
              type="button"
              onClick={() => {
                alternar(detalle);
                setDetalle(null);
              }}
              className={`min-h-12 w-full rounded-xl text-sm font-bold ${
                marcados.includes(detalle.slot)
                  ? "border border-brand-border bg-brand-card2 text-white"
                  : "bg-brand-green text-black"
              }`}
            >
              {marcados.includes(detalle.slot) ? "Quitar de mi selección" : "Agregar a mi selección"}
            </button>
          </div>
        </div>
      )}
    </div>
  );
}
