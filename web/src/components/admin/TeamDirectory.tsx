"use client";

import { useState } from "react";
import { supabase } from "@/lib/supabase";

type Member = {
  id: string;
  full_name: string | null;
  city: string | null;
  avatar_url: string | null;
  admin_country_scope: string | null;
  admin_can_manage_payouts: boolean | null;
};

const countries: Record<string, string> = { MX: "México", US: "Estados Unidos", CA: "Canadá" };

export default function TeamDirectory() {
  const [members, setMembers] = useState<Member[]>([]);
  const [scope, setScope] = useState("");
  const [status, setStatus] = useState<"idle" | "loading" | "ready" | "error">("idle");
  const load = async () => {
    setStatus("loading");
    try {
      const { data, error } = await supabase.from("profiles")
        .select("id,full_name,city,avatar_url,admin_country_scope,admin_can_manage_payouts")
        .eq("role", "admin_ops").order("full_name");
      if (error) throw error;
      setMembers(data ?? []);
      setStatus("ready");
    } catch {
      setStatus("error");
    }
  };
  const visible = members.filter(member => !scope || member.admin_country_scope === scope);
  return (
    <section className="space-y-3 rounded-2xl border border-brand-border bg-brand-card p-4">
      <div className="flex flex-wrap items-center justify-between gap-2">
        <h3 className="text-base font-semibold text-white">Mi equipo</h3>
        <button type="button" onClick={load} disabled={status === "loading"} className="py-2 text-sm font-semibold text-brand-green">
          {status === "idle" ? "Ver cuentas" : status === "loading" ? "Cargando…" : "Actualizar"}
        </button>
      </div>
      <p className="text-xs text-brand-muted">Cuentas operativas por país. La ciudad del perfil no limita el acceso.</p>
      {status === "error" && <p role="alert">No se pudo consultar el equipo. Pulsa Actualizar.</p>}
      {status === "ready" && (
        <>
          <div className="flex flex-wrap gap-2">
            {["", ...Object.keys(countries)].map(code => (
              <button key={code} type="button" aria-pressed={scope === code} onClick={() => setScope(code)}
                className={`rounded-lg px-3 py-2 text-sm ${code === scope ? "bg-brand-green/10 text-brand-green" : "text-brand-muted"}`}>
                {countries[code] ?? "Todos"}
              </button>
            ))}
          </div>
          {!visible.length && <p role="status" className="text-sm text-brand-muted">Sin cuentas visibles para este filtro.</p>}
          <div className="grid gap-3 md:grid-cols-2 xl:grid-cols-3">
            {visible.map(member => (
              <div key={member.id} className="flex items-center gap-3 rounded-xl bg-brand-bg p-3">
                <div className="grid h-11 w-11 shrink-0 place-items-center overflow-hidden rounded-full bg-brand-green/10 text-brand-green">
                  {member.avatar_url ? (
                    // eslint-disable-next-line @next/next/no-img-element
                    <img src={member.avatar_url} referrerPolicy="no-referrer" className="h-full w-full object-cover" alt="" />
                  ) : member.full_name?.trim().charAt(0).toUpperCase() || "?"}
                </div>
                <div className="min-w-0 space-y-1 break-words text-xs">
                  <p className="text-sm font-semibold text-white">{member.full_name || "Sin nombre"}</p>
                  <p className="text-brand-muted">{countries[member.admin_country_scope ?? ""] ?? "Sin país asignado"}{member.city && " · " + member.city}</p>
                  <p className={member.admin_can_manage_payouts ? "text-yellow-400" : "text-white"}>
                    {member.admin_can_manage_payouts == null ? "Permiso de pagos desconocido" : member.admin_can_manage_payouts ? "Gestión de pagos habilitada" : "Gestión de pagos desactivada"}
                  </p>
                </div>
              </div>
            ))}
          </div>
        </>
      )}
    </section>
  );
}
