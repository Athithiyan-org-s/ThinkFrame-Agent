export type AuditCursor={created_at:string;id:string};
export type AuditCommand={scope:'workspace'|'organization';organization_id:string|null;selected_workspace_id:string|null;
  from_created_at:string|null;to_created_at:string|null;category:string|null;limit:number;before_created_at:string|null;before_id:string|null};
export type AuditEvent={id:string;actor_user_id:string|null;workspace_id:string;event_type:string;created_at:string};
export type AuditPage={events:AuditEvent[];next_cursor:AuditCursor|null};
export type NativeAuditPage={schema:'thinkframe.native-audit-page.v1';actor_id:string;workspace_id:string;organization_id:string|null;
  command:AuditCommand;scope_workspaces:string[];page:AuditPage};
const uuid=(value:unknown)=>typeof value==='string'&&/^[a-f0-9]{8}-(?:[a-f0-9]{4}-){3}[a-f0-9]{12}$/.test(value);
const stamp=(value:unknown)=>typeof value==='string'&&/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{1,6})?(?:Z|[+-]\d{2}:\d{2})$/.test(value)&&Number.isFinite(Date.parse(value));
const commandKeys=['scope','organization_id','selected_workspace_id','from_created_at','to_created_at','category','limit','before_created_at','before_id'];
function fields(value:unknown,keys:string[]):value is Record<string,any>{return !!value&&typeof value==='object'&&!Array.isArray(value)&&Object.keys(value).length===keys.length&&Object.keys(value).every(key=>keys.includes(key));}
function instant(value:string):bigint {
  const tail=(value.match(/\.(\d+)/)?.[1]??'').slice(3).padEnd(3,'0');return BigInt(Date.parse(value))*1000n+BigInt(tail);
}
export function compareAuditCursor(left:AuditCursor,right:AuditCursor){const a=instant(left.created_at),b=instant(right.created_at);return a<b?-1:a>b?1:left.id<right.id?-1:left.id>right.id?1:0;}
export function validAuditCommand(command:AuditCommand,workspace:string):boolean {
  if(!fields(command,commandKeys)||!['workspace','organization'].includes(command.scope)||!Number.isSafeInteger(command.limit)||command.limit<1||command.limit>100||
    (command.before_created_at===null)!==(command.before_id===null)||command.before_created_at!==null&&(!stamp(command.before_created_at)||!uuid(command.before_id)))return false;
  if(command.category!==null&&(typeof command.category!=='string'||!/^[a-z][a-z0-9]{0,31}$/.test(command.category)))return false;
  if(command.scope==='workspace')return ['organization_id','selected_workspace_id','from_created_at','to_created_at'].every(key=>command[key as keyof AuditCommand]===null);
  if(!uuid(command.organization_id)||command.selected_workspace_id!==null&&command.selected_workspace_id!==workspace||
    !stamp(command.from_created_at)||!stamp(command.to_created_at))return false;
  const start=instant(command.from_created_at!),end=instant(command.to_created_at!);
  return end>start&&end-start<=31n*86400n*1000000n&&
    (command.before_created_at===null||instant(command.before_created_at)>=start&&instant(command.before_created_at)<end);
}
export function confirmedAuditPage(raw:unknown,workspace:string,actor:string,command:AuditCommand):NativeAuditPage {
  if(!validAuditCommand(command,workspace)||!fields(raw,['schema','actor_id','workspace_id','organization_id','command','scope_workspaces','page'])||
    raw.schema!=='thinkframe.native-audit-page.v1'||raw.actor_id!==actor||raw.workspace_id!==workspace||raw.organization_id!==command.organization_id||
    !fields(raw.command,commandKeys)||commandKeys.some(key=>raw.command[key]!==command[key as keyof AuditCommand])||
    !Array.isArray(raw.scope_workspaces)||raw.scope_workspaces.length<1||raw.scope_workspaces.length>100||!raw.scope_workspaces.every(uuid)||
    raw.scope_workspaces.some((id:string,index:number)=>index>0&&raw.scope_workspaces[index-1]>=id)||!raw.scope_workspaces.includes(workspace)||
    (command.scope==='workspace'||command.selected_workspace_id!==null)&&(raw.scope_workspaces.length!==1||raw.scope_workspaces[0]!==workspace)||
    !fields(raw.page,['events','next_cursor'])||!Array.isArray(raw.page.events)||raw.page.events.length>command.limit)throw Error('Audit scope changed');
  let previous:AuditCursor|undefined=command.before_id?{id:command.before_id,created_at:command.before_created_at!}:undefined;
  const seen=new Set<string>();
  for(const event of raw.page.events){
    if(!fields(event,['id','actor_user_id','workspace_id','event_type','created_at'])||!uuid(event.id)||!uuid(event.workspace_id)||
      event.actor_user_id!==null&&!uuid(event.actor_user_id)||!raw.scope_workspaces.includes(event.workspace_id)||
      typeof event.event_type!=='string'||!/^[a-zA-Z0-9_.:-]{1,128}$/.test(event.event_type)||!stamp(event.created_at)||seen.has(event.id)||
      previous&&compareAuditCursor(event as AuditEvent,previous)>=0||
      command.category!==null&&!event.event_type.startsWith(command.category+'.')||
      command.scope==='organization'&&(instant(event.created_at)<instant(command.from_created_at!)||instant(event.created_at)>=instant(command.to_created_at!)))throw Error('Audit page changed');
    seen.add(event.id);previous=event as AuditEvent;
  }
  if(raw.page.next_cursor!==null){const cursor=raw.page.next_cursor;
    if(!fields(cursor,['created_at','id'])||!stamp(cursor.created_at)||!uuid(cursor.id)||raw.page.events.length!==command.limit||
      compareAuditCursor(cursor as AuditCursor,raw.page.events[raw.page.events.length-1])!==0)throw Error('Audit cursor changed');
  }
  return raw as NativeAuditPage;
}
export function sameAuditPage(left:NativeAuditPage,right:NativeAuditPage):boolean {
  return left.scope_workspaces.join(',')===right.scope_workspaces.join(',')&&left.page.events.length===right.page.events.length&&
    left.page.events.every((event,index)=>['id','actor_user_id','workspace_id','event_type','created_at'].every(key=>event[key as keyof AuditEvent]===right.page.events[index][key as keyof AuditEvent]))&&
    (left.page.next_cursor===null?right.page.next_cursor===null:right.page.next_cursor!==null&&compareAuditCursor(left.page.next_cursor,right.page.next_cursor)===0);
}
