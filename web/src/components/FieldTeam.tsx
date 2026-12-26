"use client";

import React from "react";
import { makeTeamPanel } from "@/shared/TeamPanel";
import { supabase } from "@/lib/supabase";

function pickPhoto(): Promise<string | null> {
  return new Promise((resolve,reject) => {
    const input = document.createElement("input");
    input.type = "file";
    input.accept = "image/jpeg,image/png,image/webp";
    input.oncancel = () => resolve(null);
    input.onchange = async () => {
      const file = input.files?.[0];
      if (!file) return resolve(null);
      try {
        if (file.size > 12000000 || !["image/jpeg","image/png","image/webp"].includes(file.type)) throw new Error();
        const image = await createImageBitmap(file);
        const canvas = document.createElement("canvas");
        canvas.width = canvas.height = 192;
        const side = Math.min(image.width,image.height);
        const ctx = canvas.getContext("2d");
        if (!ctx) throw new Error();
        ctx.drawImage(image,(image.width-side)/2,(image.height-side)/2,side,side,0,0,192,192);
        image.close();
        resolve(canvas.toDataURL("image/jpeg",0.75));
      } catch { reject(new Error("Elige una imagen JPG, PNG o WebP de hasta 12 MB.")); }
    };
    input.click();
  });
}

const tones = {normal:"text-white",title:"text-base font-semibold text-white",late:"font-semibold text-red-400 [html[data-admin-theme=light]_&]:text-red-700",good:"font-semibold text-brand-green",muted:"text-white opacity-75"};
export default makeTeamPanel({
  rpc: (fn,args)=>supabase.rpc(fn,args),
  confirm: async message=>window.confirm(message),
  pickPhoto,
  Box: ({children,row,card})=><div className={`flex min-w-0 gap-3 ${row?"flex-wrap items-center":"flex-col"} ${card?"rounded-2xl border border-brand-border bg-brand-card p-4":""}`}>{children}</div>,
  Line: ({children,tone="normal"})=><p className={`min-w-0 break-words text-sm ${tones[tone]}`}>{children}</p>,
  Field: ({label,value,change,numeric})=><label className="block text-sm text-white">{label}
    <input value={value} onChange={e=>change(e.target.value)} autoComplete="off" inputMode={numeric?"decimal":"text"}
      className="mt-1 block w-full rounded-lg border border-brand-border bg-brand-bg p-3 text-base text-white"/>
  </label>,
  Button: ({label,run,active,disabled})=><button type="button" onClick={run} disabled={disabled}
    className={`min-h-11 break-words rounded-xl border px-3 py-2 text-sm font-semibold disabled:opacity-50 ${active?"border-brand-green/30 bg-brand-green/10 text-brand-green":"border-brand-border bg-brand-bg text-white"}`}>{label}</button>,
  // eslint-disable-next-line @next/next/no-img-element
  Photo: ({uri})=><img src={uri} alt="" className="h-12 w-12 rounded-full object-cover" />,
});
