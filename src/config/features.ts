/**
 * Banderas de funcionalidad.
 *
 * Interruptores de una sola línea para esconder o mostrar partes de la app
 * sin borrar nada. Cambiar el valor y recompilar es todo lo que hace falta.
 */

/**
 * «Arma mi fiesta» visible en la interfaz.
 *
 * DESACTIVADA para el primer lanzamiento público (decisión del 2026-10-31).
 *
 * Qué apaga: ÚNICAMENTE los tres accesos visibles al usuario.
 *   1. HomeScreen — tarjeta «Arma mi fiesta»     → PartyBuilder
 *   2. HomeScreen — tarjeta «Continuar mi fiesta» → PartyNeeds
 *   3. ReservationsScreen — componente BuildPartyCta (sus dos usos)
 *
 * Qué NO toca, a propósito:
 *   · Las rutas PartyBuilder / PartyNeeds / PartyProposal siguen registradas
 *     en AppNavigator. Es deliberado: si alguien llega por un estado guardado
 *     o una navegación en curso, la pantalla responde en vez de reventar.
 *   · Las pantallas, los componentes y partyDraft.ts quedan intactos.
 *   · La persistencia de la Fase 2 (sql/748) y el contrato de `version` no se
 *     tocan. Los borradores guardados siguen ahí y se recuperan al reactivar.
 *   · Las tablas party_proposals y party_proposal_items no se tocan.
 *
 * Para reactivarlo: poner `true` aquí. No hace falta nada más.
 */
export const ARMA_MI_FIESTA_VISIBLE = false;
