# Calendario administrativo de Daricefy

Auditoría y verificación local del 18 de diciembre de 2026. La aplicación Expo y el Dashboard de Next.js consultan el mismo modelo de Supabase mediante los clientes autenticados que ya utiliza cada plataforma.

## Comparación

| Funcionalidad | Estado encontrado | Resultado |
| --- | --- | --- |
| Mes, año, navegación, día actual, selección, indicadores, varios eventos y orden por hora | Existente en móvil, pero no en web. La pantalla móvil era un archivo local aún sin seguimiento en Git. | Se conserva la cuadrícula móvil. Ambas vistas seleccionan hoy al entrar, navegan entre años y muestran las entradas del día. Las horas desconocidas quedan al final. |
| Botón Hoy | No implementado en el calendario administrativo | Disponible en ambas plataformas. Vuelve al mes y al día local actuales. |
| Carga, error, reintento y vacíos | Parcialmente implementada. Móvil tenía estos estados y actualización al volver, pero una respuesta anterior podía reemplazar el mes nuevo. | Hay actualización manual, cancelación, protección frente a respuestas tardías y mensajes distintos para día vacío, mes vacío y filtros sin resultados. Se conserva la recarga al volver en móvil. |
| Calendario del Dashboard | Parcialmente implementado en móvil mediante un icono. No implementado en web. | El móvil conserva el icono y añade el acceso con nombre en Acciones rápidas. La web integra la pestaña en el menú administrativo existente. |
| Otras vistas de eventos | Existentes. La agenda del proveedor, la ficha del cliente, las colas de revisión y la operación de eventos cumplían funciones distintas. | Conservadas. La coordinación de sonido declarada en el detalle administrativo sigue visible. |
| Fuente y agrupación | Completa y funcional para la identidad del evento móvil. Leía filas reales de `events`. Faltaban contrataciones, cliente y reservas antiguas. | Las dos vistas comparten consultas y agrupación. Una boda con cinco reservas sigue ocupando una entrada. Cada reserva sin vínculo se identifica individualmente. |
| Resumen | Parcialmente implementado. El calendario móvil tenía el total del mes. El Dashboard contaba reservas en otros indicadores. | Ambas vistas cuentan eventos únicos del mes filtrado, eventos de hoy al consultar el mes actual, próximos del mes y eventos con alguna reserva confirmada o pendiente. Las reservas sin evento tienen contador propio. |
| Filtros | No implementados en el calendario | País registrado en la reserva, estado o región, ciudad, tipo y estado del evento. Admiten combinación y limpieza. Las opciones proceden del mes consultado. |
| Tarjetas | Parcialmente implementadas en móvil. Mostraban fecha, hora inicial, tipo, nombre y ubicación parcial. | Añaden cliente, fin, estado del evento, proveedores contratados y estados de contratación y pago disponibles. El detalle distingue cada reserva y cada cotización. |
| Detalle | Existente en móvil, pero no en web. `AdminEventDetail` abría desde expediente y revisión. El calendario no lo enlazaba. Errores de consulta podían parecer registros inexistentes. | El calendario móvil abre la pantalla existente. La web incorpora el detalle dentro de la pestaña. Se conserva la alerta de equipo y se muestran dirección, horarios, proveedores, servicios, importes registrados, estado por reserva y observaciones cuando existen. Error y registro ausente tienen presentaciones distintas. |
| Permisos | Ruta móvil registrada para `admin`. El calendario anterior dependía de la navegación y de RLS. El comentario que prometía cero filas a cualquier otro rol era incorrecto. | Verificación de perfil y cuenta en móvil. En web, la pestaña requiere el perfil administrativo obtenido del servidor y la misma cuenta activa. El acceso directo sin perfil se cierra. Se comprobó la exclusión de `admin_ops` con sesiones simuladas. |
| Temas y localización | Español e inglés en móvil, con colores oscuros fijos. La web tenía tema administrativo claro y oscuro y un Dashboard en español. No había lógica administrativa de calendario compartida. | El móvil sigue el esquema del dispositivo con paletas Daricefy. La web sigue el interruptor del Dashboard y permite cambiar el idioma del calendario. Ambos usan los mismos textos del proyecto y fechas civiles localizadas. |
| Agenda semanal, recordatorios, asignaciones y alertas nuevas | No implementadas en este calendario | Se conservaron los flujos operativos existentes. El alcance entregado es mensual. |
| RLS y datos desplegados, y experiencia en hardware | No verificables con la evidencia disponible | Las pruebas utilizaron datos locales. Queda pendiente recorrer una instalación nativa y un entorno autenticado con registros reales autorizados. |

## Cómo interpretar los datos

- La fecha principal es `events.event_date`. Las reservas vinculadas se traen por la fecha del evento padre, incluso si el servicio tiene una fecha distinta. Las reservas sin `event_id` se consultan por su propia fecha. Nunca se emparejan por nombre, dirección, proveedor o coincidencia de horarios.
- El número en el día cuenta eventos canónicos. El rombo indica que también hay reservas sin evento. Una fecha con solo reservas antiguas muestra el rombo y mantiene esas reservas accesibles.
- Los próximos eventos son posteriores a hoy, dentro del mes filtrado, y excluyen terminados y cancelados. «Con reserva confirmada» exige al menos una reserva `confirmed`. «Con reserva pendiente» usa los estados explícitos de espera de pago o confirmación y el estado histórico `pending`. Estos indicadores pueden coincidir en un evento con varios servicios. El evento mantiene su propio estado.
- Los proveedores contratados se cuentan por `group_id` distinto con una reserva vigente o cumplida, según el criterio de `client_get_event_dashboard` en SQL 692. Una cotización sin reserva no aumenta el contador. Las cotizaciones que devuelve `admin_get_event_detail` siguen visibles en el detalle.
- El nombre del cliente proviene del perfil relacionado. La ubicación principal procede del evento. Si falta un campo, se utiliza un dato de sus reservas o cotizaciones vinculadas cuando hay un único valor conocido. El país es el registrado en la reserva, cuyo esquema histórico contempla un valor predeterminado. Si hay países contradictorios se omite el país agregado. La aplicación no deduce países a partir del cliente, la moneda o el nombre de una ciudad.
- El detalle conserva horarios locales, incluida una hora final después de medianoche. Las fechas SQL de tipo DATE se tratan como fechas civiles. No hay conversión de la hora de la sede a la zona del administrador. La referencia para «Hoy» es el calendario local del dispositivo.
- El servicio puede mostrar el nombre de paquete guardado en la cotización y el género o servicio declarado por el proveedor. El lector soporta esquemas anteriores sin `preset_package_name`. SQL 722 documenta la retirada de la tabla histórica `packages`.
- Las consultas del mes se limitan por fecha y se paginan por identificador. La búsqueda de notas, dirección completa y datos detallados se hace al abrir un solo registro. El móvil virtualiza las tarjetas del día y la web presenta hasta 25 por tanda.

## Pagos, permisos y trabajo simultáneo

Se lee `reservations.payment_status` por contratación. Un importe cotizado o contratado se etiqueta como importe. Los pagos de distintos proveedores o monedas no se suman. Los comprobantes, los fondos recibidos por el proveedor y el dinero recibido por Daricefy requieren información distinta.

El trabajo local de anticipos contiene SQL 773 con `deposit_payment_proofs`, vinculado por `reservation_id`, y un flujo de revisión. La versión desplegada de ese contrato no se verificó. Para una integración posterior, la lectura administrativa debe devolver el estado oficial de revisión, el receptor, la moneda y el saldo autorizado por reserva. Un comprobante enviado o pendiente de revisión solo acredita su presentación. Para mostrar aprobación o rechazo hay que leer la decisión registrada. El saldo restante y el pago completo deben proceder de la fuente financiera oficial. El calendario no necesita rutas privadas de comprobantes ni operaciones de revisión.

Se inspeccionaron las reglas locales de `events` y el control de rol de `admin_get_event_detail`. RLS permite a determinados clientes y proveedores consultar sus propios registros, de ahí la importancia de la guarda adicional de navegación. El Dashboard web general ya tenía una ruta que intenta crear un perfil a partir de metadatos cuando falla la lectura del perfil. El enlace directo al calendario exige un perfil existente. Revisar ese comportamiento para todo el Dashboard y auditar las políticas desplegadas son trabajos independientes de la modificación autorizada.

La rama inicial era `chore/expo-sdk-54-to-57-upgrade`, 16 commits por delante de su referencia remota. Ya había cambios en navegación, ambos Dashboards, traducciones, pantallas de reservas, finanzas, SQL, funciones y la caché de Next.js. Se modificaron puntos concretos de integración y se usó una copia temporal para ejecutar Next.js. No se ejecutaron migraciones, operaciones financieras, commits, push ni despliegues.

## Archivos

| Situación | Archivos |
| --- | --- |
| Móvil modificado | `src/screens/admin/AdminCalendarScreen.tsx` (preexistente sin seguimiento), `src/screens/admin/EventDetailScreen.tsx`, `src/screens/admin/DashboardScreen.tsx` |
| Web modificada | `web/src/app/dashboard/admin/page.tsx` |
| Traducciones modificadas | `src/i18n/locales/es.json`, `src/i18n/locales/en.json` |
| Código creado | `shared/adminCalendar.ts`, `shared/useAdminCalendar.ts`, `web/src/components/admin/AdminCalendar.tsx`, `scripts/adminCalendar.test.cjs` |
| Evidencia creada | Este informe y las cuatro capturas en `docs/calendario-admin/` |

## Pruebas y acceso

- Desde la raíz, `node --test scripts/adminCalendar.test.cjs` ejecuta siete pruebas reproducibles con los SDK de Supabase de móvil y web. Pasaron los siete casos. Cubren un mes de 1,003 eventos con páginas limitadas a 73 filas, cambio de año, febrero bisiesto, fechas en México, California y UTC, horas nulas, fin después de medianoche, reservas antiguas, filtros, proveedores repetidos, países contradictorios, errores y compatibilidad con esquemas anteriores.
- En Chromium se abrió el Dashboard real de Next.js con una sesión y un transporte Supabase simulados. Se probó el enlace directo y el acceso desde Resumen, selección, orden, cinco proveedores de una boda, filtros combinados y limpieza, detalle, cambio de año, Hoy, vacío, error y reintento. Se retrasó la respuesta del mes siguiente para comprobar que no sustituía el mes visible. Se verificaron el rol limitado, ambos idiomas, el tema y la distribución a 390 y 1440 píxeles.
- Se ejecutaron las pantallas móviles mediante React Native Web a 390 píxeles, con sus componentes, tipografías y recursos de traducción, y una sesión y navegación de prueba. Pasaron selección, filtros, detalle, cambio de mes, Hoy, error y reintento, ambos temas, traducción y bloqueo del rol limitado antes de consultar. El enlace del Dashboard nativo y el registro de sus rutas se verificaron en código.
- TypeScript pasó en los dos proyectos completos y también en una comprobación aislada de las pantallas móviles del calendario. La compilación de producción de Next.js terminó correctamente en la copia temporal. Metro generó los bundles de la aplicación completa desde `index.js` para Android e iOS. Durante una primera compilación había una importación duplicada de `Calendar` en `QuotePaymentScreen.tsx`; se corrigió en el trabajo paralelo y se repitieron las verificaciones. Las capturas móviles proceden de React Native Web. No hubo ejecución en un teléfono ni emulador.
- Para probar en móvil, ejecuta `npm start` en la raíz y abre la compilación de desarrollo de Daricefy. Con un perfil `admin`, entra en **Panel → Acciones rápidas → Calendario de eventos** o toca el icono de calendario en el encabezado.
- Para probar en web, ejecuta `npm run dev` dentro de `web`, inicia sesión con un perfil `admin` y abre **Panel de administración → Calendario de eventos**. El enlace directo local es [abrir el calendario](http://localhost:3000/dashboard/admin?tab=calendar).

**Capturas con datos ficticios locales.** [Móvil claro](movil-claro.png) · [Móvil oscuro](movil-oscuro.png) · [Web de escritorio](web-oscuro.png) · [Web estrecha en claro](web-estrecha-claro.png).

## Segunda verificación · 19 de diciembre de 2026

### Detalle que puede abrir el administrador

| Información | Presentación actual y procedencia |
| --- | --- |
| Cliente, evento, lugar y horario general | Se conservan el nombre del perfil, el nombre y tipo de evento, fecha, inicio y fin, ciudad, región, país y dirección disponibles. La dirección completa se consulta al abrir el detalle. |
| Proveedores y servicios | Se conservan las reservas y cotizaciones identificadas individualmente, el nombre del proveedor, el paquete guardado en la cotización y el género o servicio registrado. La reserva leída por su propio ID se conserva incluso si el detalle histórico no devuelve al proveedor. Las observaciones proceden de `reservations.notes`. No se identificó un campo canónico de observaciones generales en `events`. |
| Horario por contratación | Se añadió la fecha propia de la reserva además de la hora. El fin previsto utiliza `reservations.hours_count` o, si falta, la duración de su cotización vinculada por `quote_id`. Un servicio de 22:30 a 02:30 muestra las dos fechas. Si falta la duración, solo se presenta el inicio conocido. |
| Precio y total contratado | Cada reserva conserva su precio. El detalle suma las contrataciones por moneda, con el conjunto de estados definido en SQL 692. Un proveedor con dos servicios contratados cuenta una vez como proveedor y aporta los precios de ambos contratos. Se excluyen cotizaciones y reservas rechazadas, canceladas o vencidas. Si falta un precio o una moneda relevante, se indica que el total está incompleto. |
| Método y meses | Se presenta `reservations.payment_method_type`, usado también por el expediente administrativo. Si falta, puede mostrarse un método inequívoco de los recibos acreditados. El plazo usa `msi_months` o el campo histórico `installment_months`. Un plazo superior a uno se etiqueta como registrado. No demuestra por sí mismo el cobro ni las cuotas liquidadas con el banco. |
| Pago completo, importe pagado y pendiente | El estado individual procede de `reservations.payment_status`. Los importes acreditados se leen de `payment_receipts.amount_minor` y su moneda, únicamente con `money_state = credited` y `settlement_status = credited`. Cada línea describe un recibo histórico. El saldo contractual cero exige reserva vigente o cumplida, estado `paid` o `fully_paid` y un único recibo acreditado positivo que coincide con precio y moneda. Las discrepancias, descuentos sin conciliar, devoluciones o simples comprobantes no se convierten en saldos numéricos. Un fallo al consultar recibos deja disponible el resto del detalle e indica el fallo. |

### Integración que depende del sistema de anticipos

Los archivos locales 773–776 documentan el trabajo concurrente de anticipos. Su despliegue y su contenido en producción no se comprobaron. Esta fase solo añadió lecturas del modelo ya utilizado de reservas, cotizaciones y recibos acreditados.

| Pregunta operativa | Fuente que deberá respaldar la presentación |
| --- | --- |
| ¿El cliente envió un comprobante y está pendiente? | SQL 773 vincula `deposit_payment_proofs.reservation_id` con la contratación. `status = pending` y `declared_amount` permiten describir la presentación y lo declarado. Los reintentos se distinguen por ID de comprobante. |
| ¿El anticipo por transferencia fue aprobado o rechazado? | El comprobante aprobado aporta `confirmed_amount`, `currency_code`, `reviewed_by` y `reviewed_at`. El rechazado conserva su decisión aun si la reserva vuelve a `unpaid`. Una aprobación puede registrar `payment_provider = bank_transfer` y `payment_method_type = transfer`. Esos códigos sin el comprobante revisado no identifican por sí solos su decisión ni su importe. |
| ¿Cuánto resta por cobrar en el evento? | SQL 775 contempla `admin_get_pending_cash_collections` con `restante`, moneda y cobrador previsto para reservas elegibles. Es una cola limitada. La ausencia de una reserva en una página no significa saldo cero. Para cubrir todo el detalle se necesita la lectura oficial por reserva o evidencia completa del cobro final. |
| ¿Quién recibió el dinero? | Para el anticipo bancario recibido por Daricefy, la evidencia prevista es el importe de la transferencia aprobada. Para el efectivo final, `event_cash_collections.amount`, `currency_code` y `collected_by_role` distinguen proveedor (`group`) y cobro por Daricefy (`admin`). `registered_by` identifica al usuario que registró la operación. No identifica automáticamente a un representante físico distinto del registrador. La asignación previa en `event_remaining_plan` indica quién debe cobrar, no quién cobró. |
| ¿Qué parte es ingreso de Daricefy? | El precio, el efectivo en custodia, el dinero recibido directamente por un proveedor y la comisión de plataforma son conceptos distintos. Una cifra neta de Daricefy o la identidad de un representante delegado requieren una fuente específica confirmada por el flujo financiero. |

### Revisión y pruebas

Se revisaron los nueve archivos de implementación de la primera fase: las tres pantallas móviles (`DashboardScreen`, `AdminCalendarScreen`, `EventDetailScreen`), la página del Dashboard web, el componente web `AdminCalendar`, `shared/adminCalendar.ts`, `shared/useAdminCalendar.ts` y los dos catálogos de traducción. También se inspeccionaron el registro de rutas, las pruebas y las definiciones SQL locales. Git no tenía entradas sin fusionar ni marcadores de conflicto en esos archivos. Los cambios financieros concurrentes permanecen en el árbol de trabajo.

- **Navegación y permisos.** En móvil ambas rutas están bajo `role === 'admin'`; las pantallas comprueban perfil y cuenta. En web se exige el perfil devuelto por `get_my_profile`, la cuenta activa y el rol del perfil actual antes de montar el calendario. Los dos clientes usan `useAdminCalendar`, `loadMonth`, `calendarView` y `loadDetail`. Se inspeccionaron las políticas locales de 03, 08, 33 y 519, y la verificación de administrador dentro de la RPC de detalle en 590. El acceso mensual y el detalle usan el cliente autenticado. El acceso de otros roles a registros propios bajo RLS no constituye acceso al panel administrativo.
- **Pruebas reproducibles.** Pasaron las 11 pruebas de `node --test scripts/adminCalendar.test.cjs` y TypeScript completo en los dos proyectos. Metro generó los bundles completos de Android e iOS. Se verificaron ambos SDK, la consulta de recibos limitada al evento, una reserva omitida por la RPC histórica, el horario nocturno, las monedas mixtas, importes ausentes y estados ambiguos. Los datos y sesiones de prueba son locales.
- **Presentación.** El detalle Next.js se ejercitó a 1440 y 390 píxeles, en ambos temas e idiomas. Se comprobó la pantalla móvil vía React Native Web a 390 píxeles en las cuatro combinaciones de tema e idioma. También se recorrieron los flujos del calendario, filtros, detalle y retorno. En una copia temporal se cambió un texto de la vista y se comprobó su actualización al recargar el mismo servidor Next.js.
- **Compilación web.** Next.js completó la compilación de producción (17 páginas estáticas). El recorrido completo de Chromium pasó con esa compilación local, incluida la exclusión de `admin_ops`. Una repetición en desarrollo se detuvo antes de consultar datos por un error de carga de JavaScript. No se reprodujo en la compilación de producción; la causa del episodio en desarrollo no quedó confirmada.
- **Pendiente de verificación.** Uso en un dispositivo nativo con instalación de desarrollo, fuentes financieras efectivamente desplegadas y RLS real. La prueba propuesta requiere autorización separada y se limitaría a lecturas de un mes y un evento acordados con una sesión administrativa, más la comprobación del bloqueo con un perfil limitado autorizado. La comprobación directa de las lecturas permite evitar escrituras auxiliares de analítica del Dashboard.

### Cómo reproducirlo en tu equipo

1. **Móvil.** En PowerShell, abre `C:\Users\dann3\Downloads\Miapp` y ejecuta `npm start -- --lan`. El script inicia Expo con `--dev-client`. Con el celular y el equipo en la misma red, abre la compilación de desarrollo de Daricefy y escanea el QR de Metro. Inicia sesión con el perfil administrador y abre **Panel → Acciones rápidas → Calendario de eventos → día → tarjeta**.
2. **Web.** En otra terminal abre `C:\Users\dann3\Downloads\Miapp\web` y ejecuta `npm run dev`. Con la sesión administrativa, abre **Panel de administración → Calendario de eventos → día → Ver detalle**, o el [enlace local directo](http://localhost:3000/dashboard/admin?tab=calendar). Si Next.js anuncia otro puerto, utiliza el que muestra la terminal. Para probar también con el navegador del teléfono, inicia tu instancia con `npm run dev -- --hostname 0.0.0.0`, busca la IPv4 del adaptador Wi-Fi mediante `ipconfig` y abre `http://IPv4-del-equipo:3000/dashboard/admin?tab=calendar` desde la misma red.
3. **Servidores que ya estén en uso.** Reutiliza el servidor de desarrollo de este proyecto. En móvil, usa **Reload** en el menú de desarrollo si la pantalla sigue abierta con datos antiguos. En web, recarga la pestaña. No se cambiaron dependencias, módulos nativos, variables de entorno ni configuraciones de Metro o Next.js. Para usar otra instancia propia de Expo hay que asignarle un puerto libre, por ejemplo `npm start -- --lan --port 8082`. Si necesitas una segunda instancia de Next.js mientras otra persona trabaja, utiliza una copia separada del proyecto para que ambas no compartan `.next`.
4. **Qué contrastar.** Selecciona un evento existente con varias contrataciones. Comprueba su contador mensual, abre sus tarjetas de proveedores y compara fecha, precio, moneda y método con el expediente. En un evento con monedas distintas aparecen totales independientes. En un contrato sin recibo acreditado no aparece un importe acreditado ficticio.

**Capturas del detalle con datos de prueba.** [Móvil claro en español](detalle-movil-light-es.png) · [Móvil oscuro en inglés](detalle-movil-dark-en.png) · [Web de escritorio en español](detalle-web-1440-es.png) · [Web estrecha en inglés](detalle-web-390-en.png).

### Vista mensual final · 20 de diciembre de 2026

Los 7 días de la semana ocupan columnas fijas. Cada celda reserva un renglón para la fecha y otro para el contador. **Hoy**, **Filtros** y **Resumen** quedan al alcance sin adelantar las tarjetas del día. Se comprobó por posición de las 31 fechas que las columnas se mantienen alineadas y que las celdas no se superponen a 320, 360, 390 y 430 píxeles en web y en la vista móvil de React Native Web. Pasaron las 11 pruebas de datos, TypeScript en ambos proyectos y el recorrido de Chromium sobre la compilación de producción de Next.js. [Única captura de la vista mensual final](vista-final.png).

### Acceso visible en la web · 20 de diciembre de 2026

Desde el resumen del panel, el administrador puede pulsar **Ver calendario de eventos** debajo del título. El botón también aparece en las demás secciones del panel general mientras el calendario está cerrado. En Chromium se comprobó que aparece en la primera pantalla a 320, 390 y 1440 píxeles. En los tres tamaños abrió la pestaña correcta y permitió consultar un evento de prueba con cinco contrataciones. Con una sesión simulada de `admin_ops` se comprobó que el acceso directo mantiene el panel de operaciones, oculta el botón y evita la consulta de eventos. Las pruebas se ejecutaron en una compilación local aislada.

### Anticipos conectados · 20 de diciembre de 2026

La sección «Integración que depende del sistema de anticipos» dejó cinco preguntas sin responder porque, cuando se escribió, los archivos 773–776 sólo existían en disco y su despliegue no se había comprobado. Ya están aplicados en producción 773, 774, 775, 777, 778 y 779, así que esas fuentes existen y se pueden leer. SQL 780 añade la clave `deposit` a cada proveedor que devuelve `admin_get_event_detail`, y el detalle del evento ahora responde las cinco.

| Pregunta | Dónde se lee ahora |
| --- | --- |
| ¿El cliente envió un comprobante y está pendiente? | `deposit.proof.status`, junto al importe declarado. |
| ¿Se aprobó o se rechazó? | `deposit.proof.status` con `confirmed_amount` y `reviewed_at`. El intento rechazado permanece visible aunque SQL 773 devuelva la reserva a `unpaid`, porque el bloque también se activa por la existencia del comprobante. |
| ¿Cuánto resta por cobrar? | `deposit.remaining`, calculado sobre `total_price` y `deposit_amount` de la propia reserva, sin depender de la cola paginada. |
| ¿Quién recibió el dinero? | `deposit.collector` indica quién debe cobrar y `deposit.collected_by_role` quién cobró, con `cash_collected` como importe. Siguen siendo campos distintos a propósito. |
| ¿Qué parte es ingreso de Daricefy? | `deposit.my_commission` y `deposit.provider_total`, con la fórmula única del sistema: `total_price - COALESCE(group_earnings, base_price)`. Si falta la ganancia registrada, ambos quedan nulos y la línea no se dibuja, en vez de afirmar un cero. |

El importe verificado por el administrador prevalece sobre el declarado por el cliente: mientras el comprobante está pendiente no existe cifra verificada y presentar la declarada como confirmada sería falso.

`admin_get_event_detail` rechaza con `not_admin` a cualquier llamada que no sea de un administrador. Se comprobó en producción, dentro de una transacción revertida, que con la sesión del dueño del grupo y con la del cliente la función no devuelve ningún dato y la comisión no aparece en la respuesta. El proveedor nunca pasa por esta función.

Las pruebas del módulo compartido subieron de 11 a 12. La nueva cubre el anticipo aprobado con cobro de Daricefy, el pendiente sin cifra verificada, el rechazado que sigue visible, la ausencia de ganancia registrada y la reserva sin anticipo, donde no debe aparecer ninguna de las seis líneas.
