import {createAppProjectStore,mountBinaryStudio} from './binary-studio.mjs';
import manifest from './app.json' with {type:'json'};

const projectStore=createAppProjectStore({resource:manifest.id,name:manifest.name,maxBytes:128*1024*1024});

export function mount(host) {
  const session=host.session();
  const view=mountBinaryStudio(host, {
    name:manifest.name,extension:manifest.extension,openExtensions:[manifest.extension],
    browserSession:true,scopedStorage:true,projectStore,
  });
  if (session.public.kind!=='registered') return view;
  const controller=new AbortController();
  const dispose=view.dispose;
  view.dispose=()=>{controller.abort();dispose();};
  view.ready.then(async()=>{
    const context=await host.storage.workspaceFileContext();
    if (!context.valid() || controller.signal.aborted) return;
    const {installRegionalShipments} = await import('./regional-shipments.mjs');
    if (context.valid() && !controller.signal.aborted) installRegionalShipments(view,context,controller.signal,manifest.id);
    const {installCargoClaims} = await import('./cargo-claims.mjs');
    installCargoClaims(view,context,controller.signal,manifest.id);
    const {installEmergencyRelief}=await import('./emergency-relief.mjs');
    installEmergencyRelief(view,context,controller.signal,host,'supplies');
    const {installCustomerDeliveries} = await import('./customer-deliveries.mjs');
    if (context.valid() && !controller.signal.aborted) installCustomerDeliveries(view,context,controller.signal,manifest.id);
    const {installTeamProjects}=await import('./team-projects.mjs');
    await installTeamProjects(view,context,controller.signal,manifest);
    const {installScanner}=await import('./native/scanner.mjs');
    if (context.valid() && !controller.signal.aborted) installScanner(view,context,controller.signal);
  }).catch(error=>{
    if (!controller.signal.aborted && ![403,404].includes(error.status)) console.warn('Fleet team controls unavailable.',error.message);
  });
  return view;
}
