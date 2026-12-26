// ARCHIVO GENERADO — NO EDITAR A MANO.
// Fuente canonica: shared/TeamPanel.tsx
// Regenerar con:   npm run sync:shared   (desde web/)
// El porque de la copia esta en web/scripts/sync-shared.mjs

import React, { useEffect, useRef, useState } from 'react';

type BoxProps = { children: React.ReactNode; row?: boolean; card?: boolean };
type Tone = 'normal' | 'muted' | 'good' | 'late' | 'title';
type TextProps = { children: React.ReactNode; tone?: Tone };
type ButtonProps = { label: string; run: () => void; active?: boolean; disabled?: boolean };
type FieldProps = { label: string; value: string; change: (s: string) => void; numeric?: boolean };
type UI = {
  Box: React.ComponentType<BoxProps>;
  Line: React.ComponentType<TextProps>;
  Button: React.ComponentType<ButtonProps>;
  Field: React.ComponentType<FieldProps>;
  Photo: React.ComponentType<{ uri: string }>;
  pickPhoto: () => Promise<string | null>;
  confirm: (text: string) => Promise<boolean>;
  rpc: (fn: string, params: {action: string; payload: Record<string, unknown>}) =>
    PromiseLike<{data: unknown; error: {message: string; code?: string} | null}>;
};
type Person = { id: string; name: string; photo?: string; reported?: string };
type Staff = Person & { linked: boolean; stopped?: string; email: string; city: string; region: string;
  country: string; starts: string; rate: number; currency: string };
type Week = { staff_id: string; name: string; week_start: string; week_end: string; rate: number;
  currency: string; recorded_at?: string; status: 'due' | 'current' | 'paid' };
type Job = { id: string; provider: string; address: string; date: string; time: string;
  currency: string; amount: number; reported?: string; finished: boolean };
type Response = { count?: number; due?: number; reports?: number; staff?: Staff[]; today?: string; weeks?: Week[]; code?: string; jobs?: Job[];
  linked?: boolean; options?: Person[]; assigned?: Person; area?: string };
type Props = { mode: 'owner' | 'worker' | 'cash'; attentionOnly?: boolean; revision?: unknown; reservation?: string; refresh?: () => Promise<void> };
const initial = { name: '', email: '', country: 'MX', region: '', city: '', starts: '', rate: '', currency: 'MXN', photo: '' };
const money = (n: number, unit: string) => Number(n).toLocaleString('es-MX', { minimumFractionDigits: 2, maximumFractionDigits: 2 }) + ' ' + unit;
const date = (s?: string) => s ? s.slice(0, 10).split('-').reverse().join('/') : '—';
const labels = { due: 'Pendientes', current: 'En curso', paid: 'Pagadas' };
const errors: Record<string, string> = {
  invalid_invite: 'El código venció, ya se usó o no corresponde a tu correo.',
  verified_account_required: 'Verifica el correo de tu cuenta antes de continuar.',
  not_reportable: 'Actualiza tus encargos. Este cobro no se puede reportar.',
  week_unavailable: 'La semana cambió o ya se registró. Actualiza la lista.',
  invalid_rate: 'Usa un importe positivo con hasta dos decimales.',
  invalid_start: 'Usa una fecha de inicio a menos de un año de hoy.',
  not_eligible: 'El encargo ya no corresponde a esa zona o persona. Actualiza la lista.',
  already_assigned: 'Ya hay una persona asignada. Revisa quién figura antes de cambiarla.',
  owner_required: 'Solo el propietario configurado puede consultar esta sección.',
};

export function makeTeamPanel(ui: UI) {
  const { Box, Line, Button, Field, Photo } = ui;
  return function TeamPanel({ mode, reservation, refresh, attentionOnly, revision }: Props) {
    const [data, setData] = useState<Response | null>(null);
    const [form, setForm] = useState(initial);
    const [tab, setTab] = useState<'list' | 'new' | 'pay'>('list');
    const [filter, setFilter] = useState<Week['status']>('due');
    const [search, setSearch] = useState('');
    const [limit, setLimit] = useState(8);
    const [code, setCode] = useState('');
    const [notice, setNotice] = useState('');
    const [failure, setFailure] = useState('');
    const [busy, setBusy] = useState(false);
    const lock = useRef(false);
    const [attention, setAttention] = useState<Response | null>(null);
    useEffect(() => {
      if (!attentionOnly && mode === 'owner') return;
      let live = true;
      const check = async () => {
        const result = await ui.rpc(mode === 'worker' ? 'team_worker' : 'team_owner',
          {action: mode==='cash' ? 'current' : 'attention', payload: reservation ? {reservation} : {}});
        if (live) setAttention(result.error ? null : result.data as Response);
      };
      void check().catch(()=>{ if (live) setAttention(null); });
      return () => { live = false; };
    }, [attentionOnly, mode, reservation, revision]);
    const call = async (action: string, payload: Record<string,unknown> = {}) => {
      const res = await ui.rpc(mode === 'worker' ? 'team_worker' : 'team_owner', {action, payload});
      if (res.error || !res.data) {
        const message = res.error?.message ?? '';
        throw new Error(errors[message] ?? (res.error?.code === '23505'
          ? 'El correo o la cuenta ya están vinculados.'
          : res.error?.code === 'PGRST202' ? 'El servicio de equipo aún no está habilitado.'
          : 'No se completó la operación. Actualiza y revisa los datos.'));
      }
      return res.data as Response;
    };
    const run = async (action = 'list', payload: Record<string,unknown> = {}, question?: string) => {
      if (lock.current) return;
      lock.current = true;
      setFailure(''); setNotice('');
      let saved = false;
      try {
        if (question && !await ui.confirm(question)) return;
        setBusy(true);
        if (action === 'pick' || action === 'photo') {
          const photo = await ui.pickPhoto();
          if (!photo) return;
          if (action === 'pick') { setForm(prev => ({...prev,photo})); return; }
          payload.photo = photo;
        }
        if (mode === 'worker') {
          const response = await call(action,payload);
          setData(response); setAttention({count:response.jobs?.filter(j=>!j.reported).length}); setCode('');
          if (action === 'report') setNotice('Reporte enviado al propietario para su revisión.');
          return;
        }
        if (action !== 'list') {
          const response = await call(action,payload);
          saved = true;
          setCode(response.code ?? '');
          if (action === 'create') { setTab('list'); setForm(initial); setSearch(''); }
          if (action === 'paid') {
            const worker = data?.staff?.find(s => s.id === payload.staff);
            setNotice('Pagada · ' + worker?.name + ' · ' + money(Number(payload.rate), String(payload.currency)) +
              ' · Semana del ' + date(String(payload.week)) + '. Solo se registró el pago.');
          }
          if (action === 'assign') { setNotice('Encargo asignado.'); await refresh?.(); }
        }
        const response = mode === 'cash' ? await call('options',{reservation}) : await call('list');
        setData(response);
        if (mode==='cash') setAttention(response);
        if (mode==='owner') setAttention(prev=>({...prev,due:response.weeks?.filter(w=>w.status==='due').length}));
        if (action === 'list') setCode('');
      } catch (e) {
        if (saved || mode !== 'owner' || action === 'list') setData(null);
        setFailure(saved ? 'Se guardó el cambio. Actualiza para consultarlo.' : e instanceof Error ? e.message : 'No se completó la operación.');
      } finally { lock.current = false; setBusy(false); }
    };
    const button = (label: string, fn: () => void, active=false) =>
      <Button key={label} label={label} run={fn} active={active} disabled={busy} />;
    const input = (key: keyof typeof initial,label: string) =>
      <Field label={label} value={form[key]} numeric={key === 'rate'} change={v=>setForm(prev=>({...prev,[key]:v}))} />;
    const title = mode === 'owner' ? 'Trabajadores y pagos' : mode === 'worker' ? 'Mis encargos de trabajo' : 'Asignar o consultar trabajador';
    const byId = new Map(data?.staff?.map(p => [p.id,p]));
    const weeks = (data?.weeks ?? []).filter(w=>w.status===filter && [w.name,byId.get(w.staff_id)?.email].join(' ').toLowerCase().includes(search.trim().toLowerCase()));
    const people = (data?.staff ?? []).filter(p=>[p.name,p.city,p.region,p.email].join(' ').toLowerCase().includes(search.trim().toLowerCase()));
    const totals = new Map<string,number>();
    for (const w of weeks) totals.set(w.currency,(totals.get(w.currency) ?? 0) + Math.round(Number(w.rate)*100));
    const person = (p: Person) => <Box row>{p.photo && <Photo uri={p.photo} />}<Line tone="title">{p.name}</Line></Box>;
    const valid = form.name.trim().length > 1 && /^[^ @]+@[^ @]+[.][^ @]+$/.test(form.email.trim())
      && form.region.trim().length > 1 && form.city.trim().length > 1 && /^\d{4}-\d\d-\d\d$/.test(form.starts)
      && /^\d{1,8}([.]\d{1,2})?$/.test(form.rate) && Number(form.rate)>0;
    if (attentionOnly && !data && !attention?.count && !attention?.due && !attention?.reports) return null;
    const due = data?.weeks?.filter(w=>w.status==='due').length ?? attention?.due ?? 0;
    const pending = data?.jobs?.filter(j=>!j.reported).length ?? attention?.count ?? 0;
    return <Box card>
      {mode==='cash' && !data && !!attention?.assigned &&
        <Line tone="good">{attention.assigned.name} · {attention.assigned.reported ? 'Reportó el cobro. Confirma el efectivo.' : 'Asignación activa'}</Line>}
      {mode==='worker' && pending>0 && <Line tone="title">Requieren atención · {pending} por cobrar</Line>}
      {mode==='owner' && due>0 && <Line tone="late">Pagos semanales pendientes · {due}</Line>}
      {mode==='owner' && !!attention?.reports && <Line tone="title">Cobros reportados · {attention.reports}. Revisa Finanzas → Anticipos → Efectivo.</Line>}
      {!data ? button(busy ? 'Consultando…' : title,()=>run(),true) :
        <Box row><Line tone="title">{title}</Line>{button('Actualizar',()=>run())}
          {button('Cerrar',()=>{ setSearch(''); setData(null); setCode(''); setForm(initial); setNotice(''); setTab('list'); })}</Box>}
      {!!failure && <Line tone="late">{failure}</Line>}
      {!!notice && <Line tone="good">{notice}</Line>}
      {busy && !!data && <Line tone="muted">Procesando…</Line>}
      {!!code && mode === 'owner' && <Box card>
        <Line tone="title">Código de activación · 24 horas</Line>
        <Line tone="good">{code}</Line>
        <Line>Compártelo en privado. La persona deberá registrarse como cliente con el correo indicado, verificarlo y abrir Mis encargos de trabajo.</Line>
        {button('Ocultar código',()=>setCode(''))}
      </Box>}
      {data && mode === 'owner' && <>
        <Box row>{button('Equipo',()=>{setTab('list');setSearch('')},tab==='list')}
          {button('Alta',()=>{setTab('new');setCode('');setForm({...initial,starts:data.today ?? ''})},tab==='new')}
          {button('Pagos semanales',()=>{setTab('pay');setSearch('');setCode('');setFilter('due')},tab==='pay')}</Box>
        {tab==='new' && <>
          {input('name','Nombre del trabajador')}{input('email','Correo para activar su cuenta')}
          {form.photo && <Photo uri={form.photo} />}
          <Box row>{button(form.photo?'Cambiar foto':'Elegir foto',()=>run('pick'))}
            {!!form.photo && button('Quitar foto',()=>setForm({...form,photo:''}))}</Box>
          <Line>País de los encargos</Line>
          <Box row>{['MX','US','CA'].map((country,i)=>button(['México','Estados Unidos','Canadá'][i],
            ()=>setForm({...form,country,currency:['MXN','USD','CAD'][i]}),form.country===country))}</Box>
          {input('region','Estado o provincia')}{input('city','Ciudad o municipio')}
          {input('starts','Primer día de trabajo · AAAA-MM-DD')}
          {input('rate','Pago por semana · sin separadores de miles')}
          <Box row>{['MXN','USD','CAD'].map(currency=>button(currency,()=>setForm({...form,currency}),form.currency===currency))}</Box>
          <Line tone="muted">Cada semana dura siete días desde el inicio. La ficha no da permisos de administrador.</Line>
          <Button label="Crear ficha y código" active disabled={busy||!valid}
            run={()=>run('create',form,'¿Crear la ficha de '+form.name+' por '+money(Number(form.rate),form.currency)+' semanales desde el '+date(form.starts)+'?')} />
        </>}
        {tab==='list' && <>
          <Field label="Buscar por nombre, correo o ciudad" value={search} change={setSearch}/>
          {!people.length && <Line tone="muted">No hay trabajadores para mostrar.</Line>}
          {people.slice(0,limit).map(p=><Box card key={p.id}>
            {person(p)}<Line>{p.email}</Line><Line>{[p.city,p.region,p.country].join(', ')}</Line>
            <Line>{money(p.rate,p.currency)} por semana · Inicio {date(p.starts)}</Line>
            <Line tone={p.stopped?'muted':p.linked?'good':'normal'}>{p.stopped?'Baja · '+date(p.stopped):p.linked?'Cuenta vinculada':'Activación pendiente'}</Line>
            {!p.stopped && <Box row>
              {!p.linked && button('Nuevo código',()=>run('invite',{staff:p.id},'¿Anular el código anterior y generar otro para '+p.name+'?'))}
              {button('Actualizar foto',()=>run('photo',{staff:p.id}))}
              {button('Dar de baja',()=>run('stop',{staff:p.id},'¿Quitar el acceso de '+p.name+' y cancelar sus encargos? Revisa el efectivo pendiente y la semana parcial por separado.'))}
            </Box>}
          </Box>)}
          {people.length>limit && button('Ver más',()=>setLimit(limit+8))}
        </>}
        {tab==='pay' && <>
          <Box row>{(['due','current','paid'] as const).map(f=>button(labels[f],()=>{setFilter(f);setLimit(8)},filter===f))}</Box>
          <Field label="Buscar por nombre o correo" value={search} change={setSearch} />
          <Line tone="muted">Semanas de siete días · Hora del centro de México. Usa «Marcar pagado» después de entregar el dinero.</Line>
          {Array.from(totals).map(([cur,cents])=><Line key={cur} tone={filter==='due'?'late':filter==='paid'?'good':'title'}>{labels[filter]} · {money(cents/100,cur)}</Line>)}
          {!weeks.length && <Line>Sin semanas en esta sección.</Line>}
          {weeks.slice(0,limit).map(w=><Box card key={w.staff_id+w.week_start}>
            <Line tone="title">{w.name}</Line><Line tone="muted">{byId.get(w.staff_id)?.email}</Line><Line>{date(w.week_start)} – {date(w.week_end)}</Line>
            <Line tone={w.status==='paid'?'good':w.status==='due'?'late':'normal'}>
              {w.recorded_at?'Pagada · '+new Date(w.recorded_at).toLocaleDateString('es-MX',{timeZone:'America/Mexico_City'}):w.status==='due'?'Pendiente':'En curso'} · {money(w.rate,w.currency)}
            </Line>
            {!w.recorded_at && button('Marcar pagado',()=>run('paid',{staff:w.staff_id,week:w.week_start,rate:w.rate,currency:w.currency},
              '¿Ya entregaste '+money(w.rate,w.currency)+' a '+w.name+' ('+byId.get(w.staff_id)?.email+') por la semana del '+date(w.week_start)+' al '+date(w.week_end)+'? Solo se registrará el pago.'))}
          </Box>)}
          {weeks.length>limit && button('Ver más semanas',()=>setLimit(limit+8))}
        </>}
      </>}
      {data && mode === 'cash' && <>
        <Line>{data.area || 'Reserva sin zona completa'}</Line>
        {data.assigned ? <>
          {person(data.assigned)}
          <Line tone="good">{data.assigned.reported?'Reportó el cobro. Verifica el efectivo antes de registrarlo.':'Responsable del cobro'}</Line>
          <Line>Para cambiar de trabajador, retira el encargo eligiendo «Voy yo» y vuelve a abrir esta opción.</Line>
        </> : <>
          {!data.options?.length && <Line>Sin trabajadores vinculados para esta zona o el evento ya terminó.</Line>}
          {data.options?.map(p=><Box card key={p.id}>{person(p)}
            {button('Enviar a cobrar',()=>run('assign',{reservation,staff:p.id},'¿Asignar este cobro a '+p.name+'? Se avisará que cobra Daricefy.'))}
          </Box>)}
        </>}
      </>}
      {data && mode === 'worker' && (data.linked ? <>
        {!data.jobs?.length && <Line>Sin encargos pendientes.</Line>}
        {data.jobs?.map(j=><Box key={j.id} card>
          <Line tone="title">{j.provider || 'Evento'} · {date(j.date)} {j.time?.slice(0,5)}</Line>
          <Line>{j.address || 'Confirma la dirección con el propietario.'}</Line>
          <Line tone="good">Efectivo a cobrar · {money(j.amount,j.currency)}</Line>
          {j.reported ? <Line>Reportado al propietario · Pendiente de confirmación</Line> : j.finished
            ? button('Reportar efectivo recibido',()=>run('report',{id:j.id},'¿Recibiste '+money(j.amount,j.currency)+'? El propietario debe confirmar el cobro.'))
            : <Line tone="muted">Podrás reportar el cobro cuando termine el evento.</Line>}
        </Box>)}
      </> : <>
        <Field label="Código privado del propietario" value={code} change={setCode} />
        <Button label="Vincular mi cuenta" disabled={busy||code.trim().length!==32} run={()=>run('join',{code:code.trim()})} />
      </>)}
    </Box>;
  };
}
