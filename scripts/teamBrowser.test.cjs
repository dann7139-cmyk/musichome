// Run from workspace root via node scripts/teamOperations.test.cjs --web.
// All RPC calls go to the in-memory fixtures, never to Supabase.
const { chromium } = require('playwright')
const ts = require('typescript')
const tw = require('../web/node_modules/tailwindcss')
const postcss = require('../web/node_modules/postcss')
const fs = require('node:fs')
const assert = require('node:assert/strict')

function compile(path) {
  return ts.transpileModule(fs.readFileSync('web/src/'+path,'utf8'), {
    fileName:path, compilerOptions: { jsx:ts.JsxEmit.React, target:ts.ScriptTarget.ES2022,
      module:ts.ModuleKind.CommonJS, esModuleInterop:true }
  }).outputText
}

module.exports = async ({db,runAs,call,id,start,owner}) => {
  const browser=await chromium.launch({headless:true})
  try {
    const p=await browser.newPage()
    p.setDefaultTimeout(4000)
    await p.route('**/*',route=>route.abort())
    p.on('dialog',d=>d.accept())
    const source=fs.readFileSync('web/src/app/globals.css','utf8').replace(/^@import.*$/gm,'')
    const css=await postcss([tw({...require('../web/tailwind.config.js'),
      content:['./web/src/components/FieldTeam.tsx']})]).process(source,{from:undefined})
    await p.setContent('<main id="app" class="p-4 admin-theme-root"></main>')
    await p.addStyleTag({content:css.css})
    for (const lib of ['react','react-dom']) {
      await p.addScriptTag({path:'web/node_modules/'+lib+'/umd/'+lib+'.production.min.js'})
    }
    await p.exposeFunction('teamCall',async(fn,{action,payload})=>{
      try {return {data:await call(fn,action,payload)}}
      catch(e) {return {error:{message:e.message}}}
    })
    await p.evaluate(([shared,ui])=>{
      const modules={react:React,'@/lib/supabase':{supabase:{rpc:window.teamCall}}}
      function read(js) {
        const obj={}
        new Function('require','exports',js)(name=>modules[name],obj)
        return obj
      }
      modules['@/shared/TeamPanel']=read(shared)
      const Component=read(ui).default
      const app=ReactDOM.createRoot(document.querySelector('#app'))
      window.renderPanel=(mode,reservation)=>app.render(React.createElement(Component,{key:mode,mode,reservation}))
      window.renderPanel('owner')
    },[compile('shared/TeamPanel.tsx'),compile('components/FieldTeam.tsx')])
    const click=name=>p.getByRole('button',{name,exact:true}).first().click()
    async function sizes() {
      for (const width of [320,390,1280]) {
        await p.setViewportSize({width,height:800})
        assert.deepEqual(await p.evaluate(()=>[...document.querySelectorAll('div,p,button')].filter(el=>
          el.clientWidth>0&&el.scrollWidth>el.clientWidth+2).map(el=>el.tagName)),[])
      }
    }
    async function colors(label,green) {
      for (const theme of ['dark','light']) {
        await p.evaluate(t=>document.documentElement.dataset.adminTheme=t,theme)
        const color=await p.getByText(label).first().evaluate(el=>getComputedStyle(el).color)
        const [r,g,b]=color.match(/\d+/g).map(Number)
        assert(green ? g>r && g>b : r>g && r>b)
        console.log(theme,green?'paid':'due',color)
      }
    }
    await click('Trabajadores y pagos')
    await click('Alta')
    for (const [name,v] of [['Nombre del trabajador','Test MX'],['Correo para activar','2@example.org'],
      ['Estado o provincia','Jalisco'],['Ciudad o municipio','Guadalajara'],['Primer día',start],['Pago por semana','2000']]) {
      await p.getByLabel(name,{exact:false}).fill(v)
    }
    await sizes()
    await click('Crear ficha y código')
    const code=await p.getByText(/^[a-f0-9]{32}$/).innerText()
    await sizes()
    await click('Pagos semanales')
    assert.equal(await p.getByText(/Pendiente · 2,000/).count(),2)
    await colors(/Pendiente · 2,000/,false)
    await click('Marcar pagado')
    await p.getByText(/Solo se registró el pago/).waitFor()
    await click('Pagadas')
    await click('Actualizar')
    await p.getByText(/Solo se registró el pago/).waitFor({state:'hidden'})
    await colors(/^Pagada · [0-9]/,true)
    await sizes()
    const paid=(await owner('list')).weeks.filter(w=>w.status==='paid')
    assert.equal(paid.length,1)
    assert.equal(Number(paid[0].rate),2000)
    assert(paid[0].recorded_at)
    await runAs(2)
    await p.evaluate(()=>window.renderPanel('worker'))
    await click('Mis encargos de trabajo')
    await p.getByLabel('Código privado del propietario').fill(code)
    await click('Vincular mi cuenta')
    await p.getByText('Sin encargos pendientes.').waitFor()
    await db.exec('reset role')
    await db.query("insert into events values($1,'Jalisco','Guadalajara')",[id(6)])
    await db.query("insert into reservations(id,event_id,event_country,total_price,deposit_amount,currency_code,status,payment_provider) values($1,$2,'MX',9000,4500,'MXN','confirmed','bank_transfer')",[id(7),id(6)])
    await db.exec('set role authenticated')
    await runAs(1)
    await p.evaluate(r=>window.renderPanel('cash',r),id(7))
    await click('Asignar o consultar trabajador')
    await click('Enviar a cobrar')
    await p.getByText('Responsable del cobro').waitFor()
    await sizes()
    await db.exec("reset role;update reservations set status='completed';set role authenticated")
    await runAs(2)
    await p.evaluate(()=>window.renderPanel('worker'))
    await p.getByText(/Requieren atención/).waitFor()
    await click('Mis encargos de trabajo')
    await click('Reportar efectivo recibido')
    await p.getByText(/Reportado al propietario/).waitFor()
    assert(!/2,000|2000|9,000|9000|Pagos semanales/.test(await p.locator('body').innerText()))
    await sizes()
    console.log('OK WEB: ficha, registro semanal, activación, asignación y reporte')
  } finally { await browser.close() }
}
