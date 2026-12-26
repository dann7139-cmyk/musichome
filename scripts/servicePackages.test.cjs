const test = require('node:test');
const assert = require('node:assert/strict');
const ts = require('typescript');
const fs = require('node:fs');
require.extensions['.ts'] = (module, file) => {
  module._compile(
    ts.transpileModule(fs.readFileSync(file, 'utf8'), {
      compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2022 },
    }).outputText,
    file,
  );
};
const activeFlag = process.env.EXPO_PUBLIC_SHORT_PACKAGES;
process.env.EXPO_PUBLIC_SHORT_PACKAGES = 'false';
const {
  packageTimingIssue, isPackageBooking, packageHours, packageDescription, readPackageTime, packageEnd,
  packageCurrency,
  offersPackages,
  packageDetails,
  packageError,
  safePackageText,
} = require('../src/utils/servicePackages');
if (activeFlag !== undefined) process.env.EXPO_PUBLIC_SHORT_PACKAGES = activeFlag;
else delete process.env.EXPO_PUBLIC_SHORT_PACKAGES;
const { calcClientPrice, PRICING_DEFAULTS } = require('../src/utils/calculations');

test('Paquetes opcionales en México y Estados Unidos', () => {
  for (const g of [
    'Sonido / Iluminación', 'Fotografía', 'Cabina 360', 'Cabina fotográfica', 'Drones',
    'Espectáculo', 'Payasos', 'Mago', 'Personajes', 'Animación', 'Renta de sillas',
    'Comida',
    'Terraza',
    'Renta de brincolines',
    'Renta de sillas / Renta de mesas',
    'Barra de mixología',
  ])
    for (const country of ['México','MX','US','USA','Estados Unidos','United States'])
      assert.equal(offersPackages(g, country), true, g + country);
  for (const g of ['Banda', 'Mariachi', 'DJ', 'Comida / Banda', 'Mago / Banda', null])
    assert.equal(offersPackages(g, 'México'), false, g);
  assert.equal(offersPackages('Comida', 'Canadá'), false);
});
test('La moneda depende del país del proveedor', () => {
  for (const c of ['US','USA','Estados Unidos','United States']) assert.equal(packageCurrency(c), 'USD');
  for (const c of ['MX','Mexico','México']) assert.equal(packageCurrency(c), 'MXN');
  assert.equal(packageCurrency('CA'), null);
});
test('Admite cantidades y bloquea contactos', () => {
  for (const text of [
    '150 personas, 4 horas',
    '50 sillas y 5 mesas',
    '2 bartenders, hielo, vasos, 4 horas',
  ])
    assert.equal(safePackageText(text), true, text);
  for (const text of [
    '33 1234 5678',
    '３３１２３４５６７８',
    '33-12.34-56-78',
    'uno dos tres cuatro cinco seis siete ocho',
    'WhatsApp',
    'ventas@ejemplo.com',
    'https://ejemplo.mx',
    '@ejemplo',
  ])
    assert.equal(safePackageText(text), false, text);
});
test('Validación de precios y comisión configurada', () => {
  const pkg = { name: 'Familiar', includes_text: '150 personas', price: '2000.50' };
  assert.equal(packageError(pkg), '');
  for (const price of ['0', '0.0', '1.2.3', '12.250', '-200', '1e4', '999999999'])
    assert.ok(packageError({ ...pkg, price }));
  assert.equal(calcClientPrice(2000, PRICING_DEFAULTS.MXN.markupRate), 2300);
});
test('Conserva preferencias al cambiar o quitar paquete y proveedor', () => {
  const base = { dietary_notes: 'Sin picante', items: ['a', 'b'] };
  const chosen = packageDetails(base, 'a', { group: 'a', name: 'Clásico' });
  assert.equal(chosen.Paquete, 'Clásico');
  assert.deepEqual(packageDetails(chosen, 'a'), chosen);
  assert.deepEqual(packageDetails(chosen, 'a', null), base);
  assert.deepEqual(packageDetails(chosen, 'b'), base);
  assert.deepEqual(packageDetails(chosen, null), base);
  assert.deepEqual(packageDetails(chosen, 'b', { group: 'a', name: 'Clásico' }), base);
  assert.equal(base.Paquete, undefined);
});

const { addressReady, quoteEntryIssue } = require('../src/utils/quoteEntry');
const form = {
  price: '2000', travel: '', extra: ['', '', ''], flat: true,
  boxedIn: false, notesWarning: false, members: [],
};
test('Dirección manual requiere calle, municipio y estado', () => {
  assert.equal(addressReady('Calle 4', 'Zapopan', 'Jalisco'), true);
  for (const fields of [[' ', 'Zapopan', 'Jalisco'], ['Calle 4', '', 'Jalisco'], ['Calle 4', 'Zapopan', ' ']])
    assert.equal(addressReady(...fields), false);
});
test('Comida programada y Express no solicitan horas extra', () => {
  assert.equal(quoteEntryIssue(form), '');
  assert.match(quoteEntryIssue({...form, arrival: ''}), /llegada/);
  assert.equal(quoteEntryIssue({...form, arrival: '18:30', travel: '150.50'}), '');
});
test('Grupo con y sin disponibilidad para horas extra', () => {
  const band = {...form, flat: false};
  assert.match(quoteEntryIssue(band), /horas extra/);
  assert.equal(quoteEntryIssue({...band, boxedIn: true}), '');
  assert.equal(quoteEntryIssue({...band, extra: ['500', '900', '1200']}), '');
  assert.match(quoteEntryIssue({...band, extra: ['500', '', '1200']}), /horas extra/);
});
test('Impide enviar importes mal escritos o notas bloqueadas', () => {
  for (const price of ['-100', '0', '2.000.50', '1.000', 'abc', '100 pesos'])
    assert.ok(quoteEntryIssue({...form, price}));
  assert.ok(quoteEntryIssue({...form, travel: '-1'}));
  assert.ok(quoteEntryIssue({...form, members: ['100.2.0']}));
  assert.ok(quoteEntryIssue({...form, notesWarning: true}));
});

const { quoteDestination } = require('../src/utils/quoteDestinations');
const navSource = fs.readFileSync(require.resolve('../navigation/AppNavigator.tsx'), 'utf8');
function routesFor(role) {
  const start = navSource.indexOf("{role === '" + role + "' && (", navSource.indexOf('<Stack.Navigator', navSource.indexOf('onReady={() =>')));
  assert.ok(start > 0, role);
  const end = navSource.indexOf('</>', start);
  return new Set(Array.from(navSource.slice(start,end).matchAll(/<Stack\.Screen\s+name="([^"]+)"/g), match => match[1]));
}
for (const role of ['client','talent','group']) {
  test('Recorrido de cliente en cuenta ' + role, () => {
    const screens = routesFor(role);
    for (const screen of ['GroupDetail','QuoteForm','ClientQuoteDetail','QuotePayment','ClientReservations','OpenRequest','PartyProposal','PartyResult','PartyNeeds','EventCategoryPicker']) {
      assert.ok(screens.has(screen), role + ' · ' + screen);
    }
    assert.deepEqual(quoteDestination(role,{type:'quote_received',quote_id:'quote-1'}),
      {screen:'ClientQuoteDetail',params:{quoteId:'quote-1'}});
    assert.equal(quoteDestination(role,{type:'quote_received'}).screen,'ClientReservations');
    assert.deepEqual(quoteDestination(role,{screen:'PartyResult',event_id:'event-1'}),
      {screen:'PartyResult',params:{eventId:'event-1'}});
    assert.equal(quoteDestination(role,{screen:'AdminManagedQuotes',quote_id:'private'}),null);
  });
}
for (const role of ['admin','admin_ops']) {
  test('Avisos de Conserjería en cuenta ' + role, () => {
    const target = quoteDestination(role,{screen:'AdminManagedQuotes',quote_id:'quote-2',type:'new_quote_request'});
    assert.deepEqual(target,{screen:'AdminManagedQuotes',params:{quoteId:'quote-2'}});
    assert.ok(routesFor(role).has(target.screen));
    assert.equal(quoteDestination(role,{type:'quote_received',quote_id:'personal'}),null);
    assert.equal(quoteDestination(role,{party_followup:true,quote_id:'followup'}).screen,'Notifications');
  });
}
test('Accesos de grupo y solicitud Express', () => {
  for (const screen of ['GroupHome','GroupQuotes','GroupQuoteDetail','OpenRequests','ProposeRequest'])
    assert.ok(routesFor('group').has(screen),screen);
  assert.equal(quoteDestination(null,{type:'quote_received',quote_id:'q'}),null);
  assert.equal(quoteDestination('client',{screen:'PartyResult',event_id:''}),null);
  assert.equal(quoteDestination('client',{type:'quote_received',quote_id:'   '}).screen,'ClientReservations');
});

const { serviceSymbol, routePosition, eventZone } = require('../src/utils/serviceRoute');
const { eventCardCenter } = require('../src/utils/mapUtils');
const { generalRequest, activeDispatch, eventRegion, visibleRequests } = require('../src/utils/requestVisibility');
const { isPaid } = require('../src/utils/calculations');
const { PROVIDER_CATEGORIES } = require('../src/constants/providerCategories');

test('Cada categoría y especialidad tiene un icono', () => {
  for (const c of PROVIDER_CATEGORIES) {
    for (const genre of [c.key, ...c.genres]) assert.notEqual(serviceSymbol(genre), 'service', genre);
  }
  assert.equal(serviceSymbol('Comida'), 'food');
  assert.equal(serviceSymbol('Barra de mixología'), 'drink');
  assert.equal(serviceSymbol('Renta de brincolines'), 'party');
  assert.equal(serviceSymbol('DJ'), 'dj');
  assert.equal(serviceSymbol(null), 'service');
});

test('La ruta se invierte para el cliente sin mover los extremos', () => {
  const path = [{latitude:1,longitude:0},{latitude:2,longitude:0},{latitude:2,longitude:2}];
  assert.equal(routePosition([], 0), null);
  assert.equal(routePosition(path, .5).latitude, 2);
  // La primera mitad es la ida. La segunda recorre la misma línea de vuelta.
  assert.ok(routePosition(path, .1).latitude < routePosition(path, .4).latitude);
  assert.ok(routePosition(path, .6).latitude > routePosition(path, .9).latitude);
  assert.ok(routePosition(path, .1, true).longitude > routePosition(path, .4, true).longitude);
  assert.ok(routePosition(path, .6, true).longitude < routePosition(path, .9, true).longitude);
  assert.deepEqual(routePosition(path, .25), routePosition(path, .75));
  assert.deepEqual(routePosition(path, .25), routePosition(path, .25, true));
  for (const client of [true,false]) {
    for (const end of [.5,1]) {
      const a = routePosition(path,end - .0001,client), b = routePosition(path,end,client);
      assert.ok(Math.hypot(a.latitude-b.latitude,a.longitude-b.longitude) < .001);
    }
  }
  assert.deepEqual(routePosition(path, 0), routePosition(path, 1));
});

test('Los mapas usan pares completos de una sola fuente y una zona común', () => {
  const quote = {latitude:20.674,longitude:-103.391};
  assert.equal(eventCardCenter({latitude:21,quote:{longitude:-103}}),null);
  assert.equal(eventCardCenter({latitude:NaN,longitude:-103}),null);
  const zone = eventCardCenter({latitude:21,quote});
  assert.deepEqual(zone, eventZone(quote.latitude,quote.longitude));
  assert.notDeepEqual(zone, quote);
  assert.deepEqual(zone, eventCardCenter({event_request:quote}));
});

test('Solo estados oficiales habilitan la dirección', () => {
  for (const state of ['paid','deposit_paid','fully_paid']) assert.equal(isPaid(state),true);
  for (const state of ['accepted','confirmed','pending','pending_review','rejected',null]) assert.equal(isPaid(state),false);
});

test('Express no se duplica en programadas ni se revive vencido', () => {
  const until = '2026-12-21T21:00:00Z';
  assert.equal(generalRequest({express_window_until:until}),false);
  assert.equal(generalRequest({express_window_until:null}),true);
  assert.equal(activeDispatch({expires_at:until}, Date.parse(until)-1),true);
  assert.equal(activeDispatch({expires_at:until}, Date.parse(until)),false);
  assert.equal(activeDispatch({expires_at:'invalid'}),false);
});

test('La ciudad del evento tiene prioridad sobre la ubicación del teléfono', () => {
  assert.deepEqual(eventRegion({city:' Mérida ', municipio:'', estado:'Yucatán'}, 'Zapopan', 'Jalisco'),
    {city:'Mérida', state:'Yucatán'});
  assert.deepEqual(eventRegion({city:'', municipio:'Zapopan', estado:''}, 'Guadalajara', 'Jalisco'),
    {city:'Zapopan', state:'Jalisco'});
});

test('La lista mantiene la asignación Express propia y separa solicitudes generales', () => {
  const future = '2030-01-01T00:00:00Z';
  const rows = [{id:'regular'}, ...['mine','other','expired'].map(id => ({id, express_window_until: future}))];
  const assigned = [
    {id:'dispatch-1',request_id:'mine',expires_at:future},
    {id:'dispatch-2',request_id:'expired',expires_at:'2020-01-01T00:00:00Z'},
  ];
  const list = visibleRequests(rows, assigned, Date.parse('2026-01-01'));
  assert.deepEqual(list.map(r => [r.id,r.dispatchId]), [['regular',undefined],['mine','dispatch-1']]);
  assert.equal(list[1].dispatchExpiresAt, future);
  assert.deepEqual(visibleRequests(rows, [], Date.parse('2026-01-01')).map(r => r.id), ['regular']);
});

const { dispatchSavedRequest } = require('../src/utils/requestDispatch');

test('Express confirmado no activa una segunda ronda', async () => {
  const calls = [];
  const count = await dispatchSavedRequest(async (name, args) => {
    calls.push([name, args]);
    return {data:{ok:true, dispatched:4}};
  }, {id:'r'});
  assert.equal(count,4);
  assert.deepEqual(calls,[['dispatch_express_request',{p_request_id:'r'}]]);
});

test('Solo un cero confirmado permite la ola general y se usa el pin del evento', async () => {
  const calls = [];
  const count = await dispatchSavedRequest(async (name, args) => {
    calls.push([name,args]);
    return {data: calls.length === 1 ? {ok:true, dispatched:0} : {ok:true, notified:2}};
  }, {id:'r',latitude:21,longitude:-89}, {latitude:20,longitude:-103});
  assert.equal(count,2);
  assert.equal(calls.length,2);
  assert.deepEqual(calls[1],['notify_wave_1',{p_request_id:'r',p_event_lat:21,p_event_lng:-89,p_radius_km:50}]);
});

test('Error, respuesta incompleta o corte de conexión no causan un segundo envío', async () => {
  for (const result of [{error:'timeout'}, {data:{ok:false,dispatched:0}}, {data:{}}, null]) {
    let calls = 0;
    const count = await dispatchSavedRequest(async () => {
      calls++;
      if (!result) throw new Error('offline');
      return result;
    },{id:'r'});
    assert.equal(count,null);
    assert.equal(calls,1);
  }
});

const { requestCards } = require('../src/utils/requestVisibility');
const { requestMapCenter } = require('../src/utils/mapUtils');

test('Carrusel con 8 Express y 3 programadas conserva identidad y evita duplicar', () => {
  const express = Array.from({length:8}, (_,i) => ({id:'d'+i, request_id:'r'+i}));
  const scheduled = [{kind:'quote',id:'r0'}, {kind:'quote',id:'q1'}, {kind:'request',id:'a'},
    {kind:'request',id:'r0'}];
  const cards = requestCards(scheduled, express, 'q1');
  assert.equal(cards.length,11);
  assert.equal(cards[0].key,'quote:q1');
  assert.equal(new Set(cards.map(c => c.key)).size,11);
  assert.equal(cards.at(-1).dispatch.id,'d7');
  assert.equal(cards.filter(c => c.dispatch).length,8);
  assert.equal(cards.some(c => c.key === 'request:r0'),false);
  assert.equal(cards.some(c => c.key === 'quote:r0'),true);
});

test('Una solicitud vencida sale de la fila sin quitar otra tarjeta', () => {
  const now = Date.parse('2026-12-21T21:00:00Z');
  const active = [0,1].map(i => ({id: 'd'+i, request_id: 'r'+i,
    expires_at: new Date(now+i*3000).toISOString()})).filter(row => activeDispatch(row,now));
  assert.deepEqual(requestCards([],active).map(c => c.key),['express:d1']);
  assert.deepEqual(requestCards([],[]),[]);
});

test('Mapa de solicitud usa el pin antes que la ciudad y evita inventar destinos', () => {
  const pin = {latitude:21.1,longitude:-89.3};
  assert.deepEqual(requestMapCenter({...pin,location_city:'Zapopan'}),eventCardCenter(pin));
  assert.deepEqual(requestMapCenter({event_municipio:' Zapopan '}),requestMapCenter({location_city:'ZAPOPAN'}));
  assert.equal(requestMapCenter({location_city:'Zapopan'}).latitude,20.7214);
  assert.equal(requestMapCenter({location_city:'Sin registro',location_estado:'Jalisco'}),null);
  assert.equal(requestMapCenter({location_city:'default'}),null);
  assert.equal(requestMapCenter(null),null);
});

test('Luz y sonido es un servicio completo y no incluye DJ', () => {
  const {categoryKeyForGenre, splitGenres} = require('../src/constants/providerCategories');
  assert.equal(categoryKeyForGenre('Sonido / Iluminación'), 'luzSonido');
  assert.equal(offersPackages('DJ / Sonido / Iluminación','MX'), false);
  assert.deepEqual(splitGenres('Banda / Mariachi'), ['Banda','Mariachi']);
});
test('Solo se usa la duración explícita, sin sumar opciones simultáneas', () => {
  const item = h => ({includes_text:packageDescription({hours:h, includes_text:'Show con juegos'})});
  assert.deepEqual(readPackageTime(item('2').includes_text), {hours:'2',includes_text:'Show con juegos'});
  assert.equal(packageHours([item('3'),item('3')]), 3);
  assert.equal(packageHours([item('12'),item('')]), 12);
  assert.equal(packageTimingIssue([item('3'),item('4')]), 'different');
  assert.equal(packageTimingIssue([item('2')]), 'range');
  assert.equal(packageHours([item('2')]), null);
  assert.equal(packageHours([item('2'),item('3')]), null);
  assert.equal(packageHours([{includes_text:'2 horas de juegos'}]), null);
  assert.equal(packageHours([]), null);
  assert.equal(packageEnd('23:45',2),'01:45 (+1)');
  for (const hours of ['0','1','2','13','1.5','-2']) assert.ok(packageError({name:'Show',hours,price:'250',includes_text:''}));
});
test('Distingue reservas por paquete de tarifas por hora y selecciones de otro proveedor', () => {
  for (const q of [{preset_package_name:'Fiesta'}, {preset_package_price:400}, {package_options:[{slot:'a'}]}, {group_id:'a',category_details:{Paquete:'Show',package_provider:'a'}}]) assert.equal(isPackageBooking(q), true);
  for (const q of [null,{price_per_hour:500,package_options:[]},{group_id:'b',category_details:{Paquete:'Show',package_provider:'a'}}]) assert.equal(isPackageBooking(q), false);
});

test('Modo compatible con servidores anteriores al cambio de paquetes cortos', () => {
  const sql = file => fs.readFileSync(require('node:path').resolve(__dirname, '../sql', file), 'utf8');
  const quote = sql('51_quotes_upgrade.sql').match(/duration_hours BETWEEN (\d+) AND (\d+)/i);
  const party = sql('752_party_item_start_time.sql').match(/v_dur < (\d+) OR v_dur > (\d+)/i);
  assert.deepEqual(quote.slice(1), party.slice(1));
  for (let h = 1; h <= 13; h++) {
    const pkg = {name:'Show',hours:String(h),price:'250',includes_text:'Juegos'};
    const allowed = h >= Number(quote[1]) && h <= Number(quote[2]);
    assert.equal(!packageError(pkg), allowed);
    assert.equal(packageHours([{includes_text:packageDescription(pkg)}]), allowed ? h : null);
  }
});

test('Con servidor actualizado se admiten paquetes cortos sin heredar el horario de otro proveedor', () => {
  const path = require.resolve('../src/utils/servicePackages');
  const cached = require.cache[path];
  try {
    delete require.cache[path];
    delete process.env.EXPO_PUBLIC_SHORT_PACKAGES;
    const api = require(path);
    for (const h of [1, 2]) {
      const pkg = {name:'Animación',hours:String(h),price:'500',includes_text:'Show'};
      assert.equal(api.packageError(pkg),'');
      assert.equal(api.packageHours([{includes_text:api.packageDescription(pkg)}]),h);
      assert.equal(api.partyPackageHours(4,'A',{group:'A',hours:h},true), h);
      assert.equal(api.partyPackageHours(h,'A',undefined,true),h);
      assert.equal(api.partyPackageHours(h,'B',null,false),null);
      assert.equal(api.partyPackageHours(h,'B',{group:'A',hours:h},false),null);
    }
    assert.equal(api.offersPackages('Banda','MX'),false);
    assert.equal(api.offersPackages('Mariachi','US'),false);
  } finally {
    require.cache[path] = cached;
    if (activeFlag === undefined) delete process.env.EXPO_PUBLIC_SHORT_PACKAGES;
    else process.env.EXPO_PUBLIC_SHORT_PACKAGES = activeFlag;
  }
});

test('Luz y sonido permite extensiones independientes según traslado y descanso', () => {
  const {soundService,soundExtraIssue,soundExtraLimit} = require('../src/utils/servicePackages');
  assert.equal(soundService('Sonido / Iluminación'),true);
  for (const genre of ['DJ','Banda','DJ / Sonido / Iluminación','Payasos','Fotografía','Comida',null]) {
    assert.equal(soundService(genre),false);
  }
  assert.deepEqual([0,1,1.25,2,2.5,Infinity].map(soundExtraLimit), [0,0,1,1,2,2]);
  for (const prices of [['',''],['500',''],['','800,50'],['250','450']]) assert.equal(soundExtraIssue(prices),'');
  for (const invalid of ['0','-5','1.555','abc']) assert.ok(soundExtraIssue([invalid,'']));
});
