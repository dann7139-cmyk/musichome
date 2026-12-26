-- sql/790 — Arma mi fiesta: la alerta de las 48 h también cuando falta más de
-- una cotización.
--
-- Hallazgo de la auditoría del flujo (2026-12-22). party_internal.process_party
-- solo escalaba al Admin cuando `remaining = 1`: si DOS proveedores se quedaban
-- callados, no se avisaba a nadie. Y 24 h después expire_stale_quotes mata la
-- primera cotización a los 3 días, así que la ventana para rescatar la fiesta
-- se cerraba sin que nadie hubiera llamado a nadie.
--
-- Se amplía a `remaining > 0`. La marca escalated_48h_at sigue siendo por
-- cotización, así que cada proveedor silencioso genera UNA sola alerta.
--
-- El texto se vuelve honesto según el caso: con uno pendiente sigue diciendo
-- "los demás ya respondieron" (que es verdad); con varios dice cuántos faltan,
-- porque afirmar que los demás ya respondieron sería mentira.
--
-- Sin cambios de dinero ni del publicado en lote.

BEGIN;

DO $$
DECLARE
  v_src   text;
  v_nuevo text;
  v_viejo_md5 text;
  v_nuevo_md5 text;
BEGIN
  SELECT prosrc, md5(prosrc) INTO v_src, v_viejo_md5
  FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
  WHERE n.nspname = 'party_internal' AND p.proname = 'process_party';
  IF v_src IS NULL THEN
    RAISE EXCEPTION 'Precondicion: no existe party_internal.process_party. Abortando.';
  END IF;
  IF v_src NOT LIKE '%  if remaining=1 then%' THEN
    RAISE EXCEPTION 'Precondicion: no se encontro la guarda remaining=1. Abortando sin tocar nada.';
  END IF;

  -- 1) La guarda: de "exactamente una" a "al menos una".
  v_nuevo := replace(v_src, '  if remaining=1 then', '  if remaining>0 then');
  IF v_nuevo = v_src THEN
    RAISE EXCEPTION 'El replace() de la guarda no cambio nada. Abortando.';
  END IF;

  -- 2) El titulo, segun cuantas falten.
  v_src := v_nuevo;
  v_nuevo := replace(v_src,
    '''Arma mi fiesta · Falta una cotización'',',
    'case when remaining=1 then ''Arma mi fiesta · Falta una cotización''
          else ''Arma mi fiesta · Faltan '' || remaining || '' cotizaciones'' end,'
  );
  IF v_nuevo = v_src THEN
    RAISE EXCEPTION 'El replace() del titulo no cambio nada. Abortando.';
  END IF;

  -- 3) El cuerpo: no afirmar que los demas respondieron si no es cierto.
  v_src := v_nuevo;
  v_nuevo := replace(v_src,
    'format(''Los demás ya respondieron. Llama a %s para el evento del %s.'',service.name,ev.event_date)',
    'format(case when remaining=1
                   then ''Los demás ya respondieron. Llama a %s para el evento del %s.''
                   else ''Llama a %s para el evento del %s: lleva más de 48 h sin cotizar.'' end,
            service.name,ev.event_date)'
  );
  IF v_nuevo = v_src THEN
    RAISE EXCEPTION 'El replace() del cuerpo no cambio nada. Abortando.';
  END IF;

  -- OJO: el search_path de esta funcion es `pg_catalog, public`, NO `public`
  -- a secas como el resto. Se reescribe igual para no cambiarle el entorno de
  -- resolucion de nombres sin querer.
  EXECUTE format('CREATE OR REPLACE FUNCTION party_internal.process_party(%s) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO pg_catalog, public AS %L',
    pg_get_function_arguments('party_internal.process_party'::regproc), v_nuevo);

  SELECT md5(prosrc) INTO v_nuevo_md5
  FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
  WHERE n.nspname = 'party_internal' AND p.proname = 'process_party';
  RAISE NOTICE 'md5 antes=% despues=%', v_viejo_md5, v_nuevo_md5;
  IF v_nuevo_md5 = v_viejo_md5 THEN
    RAISE EXCEPTION 'CREATE OR REPLACE no cambio el cuerpo. Abortando.';
  END IF;
END $$;

COMMIT;
