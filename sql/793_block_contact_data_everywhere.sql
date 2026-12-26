-- sql/793 — Bloquear teléfonos, correos, enlaces y redes sociales en TODO el
-- texto que el cliente y el proveedor se escriben entre ellos.
--
-- Pedido 2026-12-22: "quiero donde el cliente escriba o grupo que no ponga
-- números o redes sociales".
--
-- Lo que ya había: la app lo valida pantalla por pantalla (validatePublicText,
-- containsBlockedContact, safePackageText) y el servidor tiene el detector
-- contains_contact_data()... pero conectado a UNA sola columna:
-- reservations.notes. O sea que la única defensa real de las demás era la
-- pantalla — y una pantalla se puede saltar (cliente viejo, API directa) o se
-- puede olvidar al agregar una pantalla nueva. Esto lo cierra en la base, que
-- es el único lugar por donde pasa todo.
--
-- Columnas cubiertas (las que una persona le escribe a la otra):
--   quotes.comments          — nota del cliente al proveedor
--   quotes.group_notes       — nota del proveedor al cliente
--   reviews.comment          — reseña pública
--   event_requests.comments  — solicitud abierta del cliente
--   groups.description       — biografía pública del proveedor
--   groups.includes_text     — "qué incluye tu precio base"
--   service_packages.name / includes_text — los paquetes
--
-- NO se tocan: el chat interno (se habilita a propósito cuando la reserva ya
-- está confirmada, ahí compartir el teléfono es justo lo que hace falta), el
-- chat del grupo con sus integrantes (es gente del mismo equipo) ni las notas
-- internas del administrador.
--
-- En UPDATE solo se revisa la columna que de verdad cambió: así una fila vieja
-- con texto heredado no bloquea una edición de otro campo. Verificado antes de
-- aplicar: hoy NINGUNA fila de esas 8 columnas trae datos de contacto, así que
-- no hay nada que limpiar.

BEGIN;

CREATE OR REPLACE FUNCTION public.reject_contact_in_text()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $$
DECLARE
  v_col   text;
  v_nuevo text;
  v_viejo text;
BEGIN
  FOREACH v_col IN ARRAY TG_ARGV LOOP
    EXECUTE format('SELECT ($1).%I::text', v_col) INTO v_nuevo USING NEW;

    -- En UPDATE, solo lo que cambió: no castigar una edición ajena al texto.
    IF TG_OP = 'UPDATE' THEN
      EXECUTE format('SELECT ($1).%I::text', v_col) INTO v_viejo USING OLD;
      IF v_nuevo IS NOT DISTINCT FROM v_viejo THEN
        CONTINUE;
      END IF;
    END IF;

    IF contains_contact_data(v_nuevo) THEN
      RAISE EXCEPTION
        'Aquí no se pueden poner teléfonos, correos, enlaces ni redes sociales. Cuando la reserva quede confirmada se abre el chat y ahí sí pueden compartir sus datos.';
    END IF;
  END LOOP;
  RETURN NEW;
END $$;

COMMENT ON FUNCTION public.reject_contact_in_text() IS
 'Trigger generico: recibe en TG_ARGV los nombres de columna a revisar con contains_contact_data(). En UPDATE solo revisa las que cambiaron. sql/793.';

CREATE OR REPLACE TRIGGER trg_contact_quotes
BEFORE INSERT OR UPDATE OF comments, group_notes ON public.quotes
FOR EACH ROW EXECUTE FUNCTION public.reject_contact_in_text('comments', 'group_notes');

CREATE OR REPLACE TRIGGER trg_contact_reviews
BEFORE INSERT OR UPDATE OF comment ON public.reviews
FOR EACH ROW EXECUTE FUNCTION public.reject_contact_in_text('comment');

CREATE OR REPLACE TRIGGER trg_contact_event_requests
BEFORE INSERT OR UPDATE OF comments ON public.event_requests
FOR EACH ROW EXECUTE FUNCTION public.reject_contact_in_text('comments');

CREATE OR REPLACE TRIGGER trg_contact_groups
BEFORE INSERT OR UPDATE OF description, includes_text ON public.groups
FOR EACH ROW EXECUTE FUNCTION public.reject_contact_in_text('description', 'includes_text');

CREATE OR REPLACE TRIGGER trg_contact_packages
BEFORE INSERT OR UPDATE OF name, includes_text ON public.service_packages
FOR EACH ROW EXECUTE FUNCTION public.reject_contact_in_text('name', 'includes_text');

COMMIT;
