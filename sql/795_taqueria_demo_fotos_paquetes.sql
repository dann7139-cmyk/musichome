-- sql/795 — Datos de PRUEBA de la taquería: fotos aprobadas y paquetes.
--
-- Pedido 2026-12-23: "pon las fotos para que se vean como si yo como admin ya
-- las hubiera aprobado, solo para ver cómo se ve".
--
-- OJO, esto NO es parte del producto: es la cuenta de prueba
-- taqueria@prueba.com / grupo "Taquería El Fogón". Las imágenes apuntan a
-- Unsplash (verificado que responden 200 image/jpeg), así que son un préstamo
-- para la demo, no archivos nuestros. Antes de usar esto con un proveedor real
-- hay que subir sus fotos por el flujo normal (publicación → aprobación).
--
-- Deja la taquería con 5 paquetes, cada uno con foto, para probar que el
-- cliente puede elegir varios y que se suman (sql/794).

BEGIN;

WITH post AS (
  INSERT INTO group_event_posts (group_id, caption, status)
  VALUES ('9f135693-fae4-4b34-a0a2-9d11501247f2',
          'Taquizas para eventos (fotos de muestra)', 'approved')
  RETURNING id
)
INSERT INTO group_event_photos (post_id, url, position)
SELECT p.id, u.url, u.pos
FROM post p,
     (VALUES
       ('https://images.unsplash.com/photo-1565299585323-38d6b0865b47?w=800&q=70', 0),
       ('https://images.unsplash.com/photo-1551504734-5ee1c4a1479b?w=800&q=70', 1),
       ('https://images.unsplash.com/photo-1601050690597-df0568f70950?w=800&q=70', 2)
     ) AS u(url, pos);

-- Los tres paquetes que ya existían toman una foto cada uno, y se agregan dos
-- más para probar el tope levantado (antes solo cabían 3).
UPDATE service_packages sp SET gallery_photo_id = f.id
FROM group_event_photos f
JOIN group_event_posts po ON po.id = f.post_id
WHERE po.group_id = '9f135693-fae4-4b34-a0a2-9d11501247f2'
  AND sp.group_id = po.group_id
  AND ((sp.slot = 'package_1' AND f.position = 0)
    OR (sp.slot = 'package_2' AND f.position = 1)
    OR (sp.slot = 'package_3' AND f.position = 2));

INSERT INTO service_packages (group_id, slot, name, includes_text, includes_alcohol, price, is_active)
VALUES ('9f135693-fae4-4b34-a0a2-9d11501247f2','package_4','Barra de postres',
        'Gelatinas, flan napolitano y fruta de temporada para 100 personas.', false, 3500, true),
       ('9f135693-fae4-4b34-a0a2-9d11501247f2','package_5','Aguas frescas',
        'Horchata, jamaica y limon con chia. Vasos y hielo incluidos.', false, 1800, true);

COMMIT;
