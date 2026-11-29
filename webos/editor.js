import '../src/styles/tokens.css';
import '../src/styles/base.css';
import '../src/styles/components.css';
import '../src/styles/shell.css';
import '../src/styles/views.css';
import '../src/styles/print.css';
import {app} from '../src/app.js';
import {createMemoryBackend} from '../src/core/backend.js';
import {createStore} from '../src/core/store.js';
import {bucketOf,COLLECTIONS} from '../src/core/schema.js';
import {buildShell} from '../src/ui/shell.js';
import {startViews} from '../src/ui/viewhost.js';
import {initTheme} from '../src/ui/theme.js';
import {setMoneyDefaults} from '../src/core/money.js';
import {recordFiles,replaceProjectFiles,projectFileBytes} from '../src/files.js';

function invalid(){throw Error('Invalid Fleet project or attachment.');}
function checkRecords(collections) {
  if(!collections || Object.keys(collections).some(k=>!COLLECTIONS.includes(k))) invalid();
  for(const name of COLLECTIONS) {
    if(!Array.isArray(collections[name])) invalid();
    const ids=new Set();
    for(const record of collections[name]){
      if(typeof record?.id!=='string' || !record.id || ids.has(record.id)) invalid();
      ids.add(record.id);
    }
  }
  const vehicles=new Set(collections.vehicles.map(v=>v.id));
  if(collections.vehicles.some(v=>typeof v.name!=='string' || !v.name.trim()) ||
     collections.serviceEntries.some(r=>!vehicles.has(r.vehicleId) || typeof r.date!=='string')) invalid();
}
window.mountJsonProject({app:'fleet',version:1,async prepare(doc,identity){
  const files=new Map();
  if(doc){
    checkRecords(doc.collections);
    if(!doc.settings || typeof doc.settings!=='object') invalid();
    for(const record of Object.values(doc.collections).flat()){
      for(const a of recordFiles(record)){
        if(typeof a.path!=='string' || !/^files\/[\w-]+\/[^/]+$/.test(a.path) || typeof doc.files?.[a.path]!=='string') invalid();
        const bytes=Uint8Array.fromBase64(doc.files[a.path]);
        if(bytes.length!==a.size) invalid();
        files.set(a.path,new Blob([bytes],{type:a.type}));
      }
    }
    if(files.size!==Object.keys(doc.files??{}).length) invalid();
  }
  const store=createStore({backend:createMemoryBackend(doc||{},{bucketOf})});
  await store.init();
  let shell,views,unsubscribe;
  return {
    activate(changed){
      app.env='webos';app.store=store;app.user={username:identity.displayName,uuid:identity.owner};
      replaceProjectFiles(files);
      history.replaceState({},'',location.pathname+location.search+'#/vehicles');
      initTheme();setMoneyDefaults({currency:store.state.settings.currency});
      shell=buildShell();document.querySelector('#app').replaceChildren(shell.root);views=startViews(shell.main);
      unsubscribe=store.subscribe(names=>{
        if(names.has('settings'))setMoneyDefaults({currency:store.state.settings.currency});
        if([...names].some(n=>n!=='sync'))changed();
      });
    },
    dispose(){unsubscribe();views.dispose();shell.dispose();},
    async snapshot(){
      const collections=structuredClone(Object.fromEntries(COLLECTIONS.map(name=>[name,store.all(name)])));
      const settings=structuredClone(store.state.settings),files={};
      for(const record of Object.values(collections).flat()) for(const a of recordFiles(record)) files[a.path]=await projectFileBytes(a.path);
      return {collections,settings,files};
    },
  };
}});
