# Equipo de operaciones y cobro en eventos

## Alcance verificado en el repositorio

El directorio de consulta está en Ajustes → Mi equipo en la app y Usuarios → Mi equipo en la web. Solo se presenta al rol `admin`. Al tocar «Ver cuentas» se consultan los perfiles `admin_ops` que la sesión puede leer. Una lista vacía no demuestra que no existan otras cuentas. La ciudad es un dato del perfil y no una autorización. El indicador de pagos refleja únicamente `admin_can_manage_payouts`.

La revisión fue estática. No se inspeccionaron las cuentas reales ni las políticas desplegadas.

| Referencia local | Hallazgo |
| --- | --- |
| sql/660_admin_ops_limited_role_and_claims.sql | Alcance por país MX, US o CA. Incluye una habilitación histórica de pagos para cuentas operativas de US. No confirma su estado actual. |
| src/hooks/useAdminClaims.ts y web/src/hooks/useAdminClaims.ts | «En trabajo» dura 30 minutos. Se usa en inasistencias, moderación de imágenes, cotizaciones de conserjería y solicitudes de proveedores. |
| sql/773_deposit_transfer_proofs.sql | Aprobar o rechazar exige el rol admin. La consulta de cuentas bancarias y el desglose de anticipos aceptan también admin_ops. Revisar además las lecturas de la tabla de comprobantes y la política dp_admin_read. |
| sql/775_event_cash_collection.sql | El plan distingue proveedor o administración. La consulta de efectivo acepta admin_ops sin limitarla al trabajador designado. La asignación a administración no identifica al empleado que asistirá. |

## Implementación local sin activar

En la app abre Ajustes → Trabajadores y pagos. En el panel web abre Usuarios → Trabajadores y pagos. El propietario puede crear una ficha con nombre, correo, foto opcional, país, estado o provincia, ciudad, fecha de inicio, importe semanal y moneda. Las fotos se reducen a JPEG y se guardan con el registro privado.

### Alta y encargos

1. Comparte el código de un solo uso por un canal privado con la persona correcta. Caduca en 24 horas. Emitir otro invalida el anterior.
2. El trabajador usa una cuenta de cliente con el mismo correo verificado, conserva su propia contraseña y pega el código en Mis encargos de trabajo. En la app está en Mi perfil y en la web en el panel del cliente. La ficha no crea credenciales ni envía correos.
3. En Finanzas → Anticipos → Efectivo abre Asignar o consultar trabajador. Solo aparecen personas activas, vinculadas y de la zona del evento. La zona requiere país, estado o provincia y municipio. Con datos incompletos no se asigna. El encargo corresponde a una reserva específica.
4. La asignación usa el plan de cobro de Daricefy. Para sustituir a una persona, cambia el plan a Voy yo y asigna a la nueva persona. El trabajador saliente pierde acceso en la siguiente consulta. Una baja también revoca sus encargos. Revisa entonces quién debe asistir y avisa de cualquier cambio.
5. El trabajador ve los datos logísticos y el efectivo de sus propios encargos. Después del evento puede reportar el cobro. El propietario debe cotejar el dinero y registrar el cobro por el flujo financiero existente. Un reporte no acredita dinero. Los avisos en pantalla se actualizan al consultar. No se envían notificaciones push personales nuevas.

### Registro de pagos

Las semanas son periodos de siete días desde el inicio individual, usando el calendario de Ciudad de México. El primer periodo vence al comenzar el octavo día. La semana actual admite registro anticipado. Los totales se muestran por moneda y según filtros. Las fichas aún sin vincular generan semanas según su fecha de inicio. Dar de baja conserva las semanas completas y los pagos anotados. Una semana parcial de baja sin pago requiere revisión manual. No se calculan impuestos, nómina legal ni prorrateos.

El propietario debe confirmar el importe y la semana después de entregar el dinero. El registro guarda la persona, la semana, el importe, la moneda, la fecha y el responsable. El servidor rechaza el doble registro. No existe reversión desde la pantalla. Los cambios de tarifa para una ficha existente requieren trabajo adicional.

## Condiciones para activación posterior

Los dos borradores SQL son una unidad de revisión. No se han aplicado a Daricefy. Antes de activar, comprobar en un entorno aislado las firmas de las funciones existentes, las políticas de tablas y archivos, los roles reales y la compatibilidad con los flujos de alta, calendario, pagos y proveedores. La carpeta sql/drafts no forma parte de una instrucción de despliegue.

- team_operations.sql contiene el esquema privado y dos funciones de acceso. Requiere vincular desde un entorno de confianza el UUID autenticado del propietario en field_team.owner. No inferirlo del nombre ni del orden de creación. Sin ese vínculo no hay acceso del propietario.
- team_access_guards.sql requiere un único administrador completo verificado y protege las acciones financieras existentes. Si hay varios administradores completos, detener la activación y revisar sus permisos. Validar también que los roles de operación actuales sigan realizando sus demás tareas. El borrador protege contra cambios de privilegios en perfiles, incluidos los intentos a través del registro.
- Confirmar que field_team queda fuera de los esquemas expuestos y que las altas de clientes exigen verificación de correo. Validar políticas adicionales de lectura y funciones instaladas que no figuren en el repositorio. Comprobar revocaciones con sesiones abiertas.
- No activar parcialmente. La publicación de app y web y los cambios sobre una base real requieren autorización aparte.

## Pruebas locales

Desde la raíz, con PGlite 0.6.3 disponible en NODE_PATH, usar `node scripts/teamOperations.test.cjs`. Para la prueba web instalar las dependencias de desarrollo de la app y web y tener Playwright con Chromium disponible. Ejecutar `node scripts/teamOperations.test.cjs --web`. El navegador usa el componente compartido y los estilos de Daricefy con una base en memoria. Las funciones financieras existentes se simulan. No incluye autenticación real, correos, dispositivos físicos ni una auditoría de producción.

Para verificar la copia web del componente compartido usar `node web/scripts/sync-shared.mjs --team-only --check`.
