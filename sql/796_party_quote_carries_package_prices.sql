-- sql/796 — En "Arma mi fiesta", la cotización le lleva al proveedor el PRECIO
-- de los paquetes que el cliente eligió, no solo sus nombres.
--
-- Hallazgo al revisar lo del 2026-12-23: en el perfil del proveedor el cliente
-- elige paquetes y la cotización viaja con preset_package_price (la suma), así
-- que al proveedor le llega el precio puesto. En Arma mi fiesta NO: ahí la
-- elección vive en party_proposal_items.category_details->>'Paquete' — solo los
-- nombres — y client_request_party_quotes creaba la cotización sin precio. El
-- proveedor tenía que sumar a mano justo lo que estamos tratando de evitar.
--
-- Ahora, antes de crear cada cotización, se buscan los paquetes activos de ESE
-- proveedor cuyo nombre aparezca dentro del texto guardado (puede traer varios
-- unidos con " + ") y se mandan:
--   preset_package_price = la suma
--   preset_package_name  = el texto tal cual
--   package_options      = la lista con slot, nombre y precio
--
-- Dos cuidados:
--   · Se usa position(nombre IN texto) y NO LIKE: un paquete llamado "50%% más
--     carne" tiene un comodín de LIKE en el nombre y emparejaría de más.
--   · Si no empareja nada, los tres campos quedan NULL y todo se comporta
--     exactamente como antes.
--
-- No mueve dinero: la comisión se sigue calculando cuando el proveedor
-- responde, sobre base + recargo.

BEGIN;

DO $$
DECLARE
  v_src text; v_nuevo text; v_md5a text; v_md5b text;
BEGIN
  SELECT prosrc, md5(prosrc) INTO v_src, v_md5a FROM pg_proc
  WHERE proname='client_request_party_quotes' AND pronamespace='public'::regnamespace;
  IF v_src IS NULL THEN RAISE EXCEPTION 'Precondicion: no existe client_request_party_quotes.'; END IF;

  v_nuevo := replace(v_src,
    'declare
  ev events;
  party party_proposals;',
    'declare
  ev events;
  party party_proposals;
  v_pkgs jsonb;
  v_pkg_total numeric;');
  IF v_nuevo = v_src THEN RAISE EXCEPTION 'declare: el texto no calzo.'; END IF;

  v_src := v_nuevo;
  v_nuevo := replace(v_src,
    '    insert into quotes(client_id,group_id,event_id,event_type,event_date,event_time,event_address,
      event_municipio,event_estado,duration_hours,num_personas,venue_covered,venue_size,needs_sound,category_details)',
    '    select coalesce(jsonb_agg(jsonb_build_object(''slot'',sp.slot,''name'',sp.name,''price'',sp.price)
                              order by sp.slot), ''[]''::jsonb),
           coalesce(sum(sp.price), 0)
      into v_pkgs, v_pkg_total
      from service_packages sp
     where sp.group_id = item.group_id
       and sp.is_active
       and sp.price is not null
       and position(sp.name in coalesce(item.category_details->>''Paquete'', '''')) > 0;

    insert into quotes(client_id,group_id,event_id,event_type,event_date,event_time,event_address,
      event_municipio,event_estado,duration_hours,num_personas,venue_covered,venue_size,needs_sound,category_details,
      preset_package_price,preset_package_name,package_options)');
  IF v_nuevo = v_src THEN RAISE EXCEPTION 'columnas: el texto no calzo.'; END IF;

  v_src := v_nuevo;
  v_nuevo := replace(v_src,
    'case when item.category in (''comida'',''renta'') then ''no'' else p_sound end,item.category_details)',
    'case when item.category in (''comida'',''renta'') then ''no'' else p_sound end,item.category_details,
      nullif(v_pkg_total, 0), nullif(item.category_details->>''Paquete'', ''''),
      nullif(v_pkgs, ''[]''::jsonb))');
  IF v_nuevo = v_src THEN RAISE EXCEPTION 'valores: el texto no calzo.'; END IF;

  EXECUTE format('CREATE OR REPLACE FUNCTION public.client_request_party_quotes(%s) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''public'' AS %L',
    pg_get_function_arguments('public.client_request_party_quotes'::regproc), v_nuevo);

  SELECT md5(prosrc) INTO v_md5b FROM pg_proc
  WHERE proname='client_request_party_quotes' AND pronamespace='public'::regnamespace;
  RAISE NOTICE 'md5 antes=% despues=%', v_md5a, v_md5b;
  IF v_md5b = v_md5a THEN RAISE EXCEPTION 'CREATE OR REPLACE no cambio el cuerpo.'; END IF;
END $$;

COMMIT;
