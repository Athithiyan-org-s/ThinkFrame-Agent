export type ProjectStudio='research'|'coding'|'documents'|'data'|'creative';
export type ProjectTaskState='planned'|'active'|'done';
export type ProjectBoardAction='list'|'create'|'read'|'rename'|'add'|'remove'|'task'|'move'|'discard'|'share'|'withdraw'|'delete'|'propose'|'accept'|'dismiss'|'set_dependencies';
export type ProjectBoardCommand={
  operation:'board';kind:'artifact';action:ProjectBoardAction;board?:string;revision?:number;
  person?:string;title?:string;item?:string;version?:number;consent?:boolean;
  replacement?:string;state?:ProjectTaskState;due?:string;command_id?:string;dependencies?:string[];
};
export type ProjectLibraryCommand={operation:'browse'|'history';kind:'artifact';offset:number;id?:string};
export type ProjectInfo={id:string;name:string;owner_id:string;revision:number};
export type ProjectTask={id:string;title:string;assigned:string;state:ProjectTaskState;due:string|null;
  dependencies:string[];blocked_by:string[];missing_dependencies:string[];dependents:string[];reopen_blocked_by:string[];
  readiness:'ready'|'blocked';dependency_reason:'dependencies_incomplete'|'dependency_unavailable'|'dependency_cycle'|null;
  allowed_states:ProjectTaskState[];can_edit_dependencies:boolean;can_discard:boolean};
export type ProjectDependencyReceipt={id:string;board:string;task:string;previous_revision:number;revision:number;dependencies:string[];changed:boolean;created_at:string};
export type ProjectArtifact={
  workspace_id:string;actor_id:string;kind:'artifact';id:string;revision:number;
  project:string;title:string;content:{studio:ProjectStudio;text:string};created_at:string;published:false;
};
export type ProjectEdit={id:string;author:string;artifact:string;version:number;proposer:string;replacement:string;created_at:string};
export type ProjectBoardPage={
  workspace_id:string;actor_id:string;boards:ProjectInfo[];members:string[]|null;
  tasks:ProjectTask[]|null;artifacts:ProjectArtifact[]|null;edits:ProjectEdit[]|null;
  dependency_limit:16;execution_authorized:false;command_id:string|null;dependency_receipt:ProjectDependencyReceipt|null;reused:boolean|null;
};

const studios:ProjectStudio[]=['research','coding','documents','data','creative'];
const states:ProjectTaskState[]=['planned','active','done'];
const actions:ProjectBoardAction[]=['list','create','read','rename','add','remove','task','move','discard','share','withdraw','delete','propose','accept','dismiss','set_dependencies'];
const encoder=new TextEncoder();
export const projectUUID=(value:unknown):value is string=>typeof value==='string'&&/^[a-f0-9]{8}-(?:[a-f0-9]{4}-){3}[a-f0-9]{12}$/.test(value);
export const projectText=(value:unknown,maximum:number,maximumBytes=maximum*4):value is string=>
  typeof value==='string'&&value.trim().length>0&&Array.from(value).length<=maximum&&encoder.encode(value).length<=maximumBytes;
export function projectDate(value:unknown):value is string{
  if(typeof value!=='string'||!/^\d{4}-\d{2}-\d{2}$/.test(value)||value.startsWith('0000-'))return false;
  const date=new Date(value+'T00:00:00Z');
  return Number.isFinite(date.getTime())&&date.toISOString().slice(0,10)===value;
}
function timestamp(value:unknown):value is string{
  return typeof value==='string'&&value.length<=40&&/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{1,6})?(?:Z|[+-]\d{2}:\d{2})$/.test(value)&&Number.isFinite(Date.parse(value));
}
function record(value:unknown,required:string[],optional:string[]=[]):Record<string,unknown>{
  if(value===null||typeof value!=='object'||Array.isArray(value))throw Error('Invalid project record');
  const row=value as Record<string,unknown>;
  if(required.some(key=>!Object.hasOwn(row,key))||Object.keys(row).some(key=>!required.includes(key)&&!optional.includes(key)))throw Error('Invalid project fields');
  return row;
}
function integer(value:unknown,maximum:number,minimum=1):value is number{
  return Number.isSafeInteger(value)&&Number(value)>=minimum&&Number(value)<=maximum;
}
function rows(value:unknown,maximum:number):unknown[]{if(!Array.isArray(value)||value.length>maximum)throw Error('Invalid project collection');return value;}
function unique<T>(values:T[],key:(value:T)=>string){if(new Set(values.map(key)).size!==values.length)throw Error('Duplicate project identity');}
function sameIDs(left:string[],right:string[]){return left.length===right.length&&left.every(value=>right.includes(value));}
function identities(value:unknown,maximum:number):string[]{
  const values=rows(value,maximum).map(value=>{if(!projectUUID(value))throw Error('Invalid dependency identity');return value;});
  if(values.some((value,index)=>index>0&&values[index-1]>=value))throw Error('Dependency identities must be unique and canonical');
  return values;
}
function artifactKey(row:ProjectArtifact){return row.actor_id+'/'+row.id;}
function sameArtifact(left:ProjectArtifact,right:ProjectArtifact){
  return left.workspace_id===right.workspace_id&&left.actor_id===right.actor_id&&left.id===right.id&&left.revision===right.revision&&
    left.kind===right.kind&&left.project===right.project&&left.title===right.title&&left.content.studio===right.content.studio&&
    left.content.text===right.content.text&&left.created_at===right.created_at&&left.published===right.published;
}
function sameTask(left:ProjectTask,right:ProjectTask){return left.id===right.id&&left.title===right.title&&left.assigned===right.assigned&&left.state===right.state&&left.due===right.due&&sameIDs(left.dependencies,right.dependencies);}
function sameEdit(left:ProjectEdit,right:ProjectEdit){return left.id===right.id&&left.author===right.author&&left.artifact===right.artifact&&left.version===right.version&&left.proposer===right.proposer&&left.replacement===right.replacement&&left.created_at===right.created_at;}
function sameRows<T>(left:T[],right:T[],key:(row:T)=>string,equal:(left:T,right:T)=>boolean){
  return left.length===right.length&&left.every(row=>{const found=right.find(value=>key(value)===key(row));return found!==undefined&&equal(row,found);});
}

function artifact(value:unknown,workspace:string,owner?:string):ProjectArtifact{
  const row=record(value,['workspace_id','actor_id','kind','id','revision','project','title','content','created_at','published']);
  const content=record(row.content,['studio','text']);
  if(row.workspace_id!==workspace||!projectUUID(row.actor_id)||(owner!==undefined&&row.actor_id!==owner)||row.kind!=='artifact'||
    !projectUUID(row.id)||!integer(row.revision,100)||!projectText(row.project,80)||!projectText(row.title,100)||
    !studios.includes(content.studio as ProjectStudio)||typeof content.text!=='string'||content.text.length<1||
    Array.from(content.text).length>12000||encoder.encode(content.text).length>32000||!timestamp(row.created_at)||row.published!==false)throw Error('Invalid artifact version');
  return {workspace_id:workspace,actor_id:row.actor_id,kind:'artifact',id:row.id,revision:row.revision,project:row.project,title:row.title,
    content:{studio:content.studio as ProjectStudio,text:content.text},created_at:row.created_at,published:false};
}

export function confirmedProjectLibrary(raw:unknown,workspace:string,actor:string,command:ProjectLibraryCommand):ProjectArtifact[]{
  if(!projectUUID(workspace)||!projectUUID(actor)||command.kind!=='artifact'||!['browse','history'].includes(command.operation)||
    !integer(command.offset,command.operation==='history'?300:30000,0)||command.offset%30!==0||
    (command.operation==='history'?!projectUUID(command.id):command.id!==undefined))throw Error('Invalid private version request');
  const result=rows(raw,30).map(value=>artifact(value,workspace,actor));
  if(command.operation==='history'&&result.some(row=>row.id!==command.id))throw Error('Invalid version history');
  unique(result,row=>command.operation==='browse'?row.id:row.id+'/'+row.revision);
  return result;
}

function validateCommand(command:ProjectBoardCommand){
  const fields:Record<ProjectBoardAction,string[]>={list:[],create:['board','title','consent'],read:['board'],rename:['board','revision','title','consent'],
    add:['board','revision','person','consent'],remove:['board','revision','person','consent'],task:['board','revision','person','title','consent'],
    move:['board','revision','item','state','consent'],discard:['board','revision','item','consent'],share:['board','revision','item','version','consent'],
    withdraw:['board','revision','item','person','consent'],delete:['board','revision','consent'],
    propose:['board','revision','item','person','version','replacement','consent'],accept:['board','revision','item','consent'],dismiss:['board','revision','item','consent'],
    set_dependencies:['board','revision','item','command_id','dependencies','consent']};
  if(!actions.includes(command.action))throw Error('Invalid project action');
  record(command,['operation','kind','action',...fields[command.action]],command.action==='task'?['due']:[]);
  if(command.operation!=='board'||command.kind!=='artifact'||command.action!=='list'&&!projectUUID(command.board)||
    !['list','read','create'].includes(command.action)&&!integer(command.revision,['delete','set_dependencies'].includes(command.action)?2147483647:2147483646)||
    !['list','read'].includes(command.action)&&command.consent!==true||
    command.person!==undefined&&!projectUUID(command.person)||command.item!==undefined&&!projectUUID(command.item)||
    command.version!==undefined&&!integer(command.version,100)||command.title!==undefined&&!projectText(command.title,command.action==='task'?200:80)||
    command.replacement!==undefined&&!projectText(command.replacement,12000,24000)||command.state!==undefined&&!states.includes(command.state)||
    command.due!==undefined&&!projectDate(command.due))throw Error('Invalid reviewed project command');
  if(command.action==='set_dependencies'&&(!projectUUID(command.command_id)||identities(command.dependencies,16).includes(command.item!)))throw Error('Invalid dependency command');
}

export function confirmedProjectBoard(raw:unknown,workspace:string,actor:string,command:ProjectBoardCommand,
  before?:ProjectBoardPage,source?:ProjectArtifact):ProjectBoardPage{
  validateCommand(command);
  if(!projectUUID(workspace)||!projectUUID(actor))throw Error('Invalid project scope');
  const value=record(raw,['workspace_id','actor_id','boards','dependency_limit','execution_authorized'],['members','tasks','artifacts','edits','command_id','dependency_receipt','reused']);
  if(value.workspace_id!==workspace||value.actor_id!==actor||value.dependency_limit!==16||value.execution_authorized!==false)throw Error('Project scope changed');
  if(command.action!=='set_dependencies'&&(value.command_id!=null||value.dependency_receipt!=null||value.reused!=null))throw Error('Unexpected dependency receipt');
  const boards=rows(value.boards,100).map(value=>{
    const row=record(value,['id','name','owner_id','revision']);
    if(!projectUUID(row.id)||!projectUUID(row.owner_id)||!projectText(row.name,80)||!integer(row.revision,2147483647))throw Error('Invalid project metadata');
    return {id:row.id,name:row.name,owner_id:row.owner_id,revision:row.revision};
  });
  unique(boards,row=>row.id);
  if(command.action==='list'||command.action==='delete'){
    if(command.action==='delete'&&boards.length||['members','tasks','artifacts','edits'].some(key=>value[key]!=null))throw Error('Invalid project list');
    if(command.action==='delete'&&(!before||before.workspace_id!==workspace||before.actor_id!==actor||before.boards.length!==1||
      before.boards[0].id!==command.board||before.boards[0].revision!==command.revision||before.boards[0].owner_id!==actor))throw Error('Unreviewed project deletion');
    return {workspace_id:workspace,actor_id:actor,boards,members:null,tasks:null,artifacts:null,edits:null,
      dependency_limit:16,execution_authorized:false,command_id:null,dependency_receipt:null,reused:null};
  }
  if(boards.length!==1||boards[0].id!==command.board)throw Error('Wrong project returned');
  const members=rows(value.members,25).map(value=>{if(!projectUUID(value))throw Error('Invalid project member');return value;});
  unique(members,value=>value);
  if(!members.includes(actor)||!members.includes(boards[0].owner_id))throw Error('Project membership changed');
  const tasks:ProjectTask[]=rows(value.tasks,100).map(value=>{
    const row=record(value,['id','title','assigned','state','dependencies','blocked_by','missing_dependencies','dependents','reopen_blocked_by','readiness','allowed_states','can_edit_dependencies','can_discard'],['due','dependency_reason']);
    if(!projectUUID(row.id)||!projectUUID(row.assigned)||!members.includes(row.assigned)||!projectText(row.title,200)||
      !states.includes(row.state as ProjectTaskState)||row.due!=null&&!projectDate(row.due))throw Error('Invalid project task');
    const dependencies=identities(row.dependencies,16),blocked=identities(row.blocked_by,16),missing=identities(row.missing_dependencies,16),
      dependents=identities(row.dependents,100),reopen=identities(row.reopen_blocked_by,100);
    const allowed=rows(row.allowed_states,3);
    if(dependencies.includes(row.id)||blocked.some(id=>!dependencies.includes(id))||missing.some(id=>!blocked.includes(id))||
      !['ready','blocked'].includes(String(row.readiness))||(row.readiness==='ready')!==(blocked.length===0)||
      (row.dependency_reason==null)!==(row.readiness==='ready')||row.dependency_reason!=null&&!['dependencies_incomplete','dependency_unavailable','dependency_cycle'].includes(String(row.dependency_reason))||
      new Set(allowed).size!==allowed.length||allowed.some(state=>!states.includes(state as ProjectTaskState)||state===row.state)||
      typeof row.can_edit_dependencies!=='boolean'||typeof row.can_discard!=='boolean')throw Error('Invalid project dependency projection');
    return {id:row.id,title:row.title,assigned:row.assigned,state:row.state as ProjectTaskState,due:row.due==null?null:row.due as string,
      dependencies,blocked_by:blocked,missing_dependencies:missing,dependents,reopen_blocked_by:reopen,readiness:row.readiness as ProjectTask['readiness'],
      dependency_reason:row.dependency_reason==null?null:row.dependency_reason as ProjectTask['dependency_reason'],allowed_states:allowed as ProjectTaskState[],
      can_edit_dependencies:row.can_edit_dependencies,can_discard:row.can_discard};
  });
  unique(tasks,row=>row.id);
  const taskIDs=new Set(tasks.map(row=>row.id));
  for(const row of tasks)if(!sameIDs(row.missing_dependencies,row.dependencies.filter(id=>!taskIDs.has(id)))||
    row.dependents.some(id=>!taskIDs.has(id))||row.reopen_blocked_by.some(id=>!taskIDs.has(id)))throw Error('Project dependency scope changed');
  const artifacts=rows(value.artifacts,20).map(value=>artifact(value,workspace));
  unique(artifacts,artifactKey);
  if(artifacts.some(row=>!members.includes(row.actor_id)))throw Error('Invalid shared artifact scope');
  const edits=rows(value.edits,12).map(value=>{
    const row=record(value,['id','author','artifact','version','proposer','replacement','created_at']);
    if(!projectUUID(row.id)||!projectUUID(row.author)||!projectUUID(row.artifact)||!projectUUID(row.proposer)||row.author===row.proposer||
      !members.includes(row.author)||!members.includes(row.proposer)||(row.author!==actor&&row.proposer!==actor)||!integer(row.version,100)||
      !projectText(row.replacement,12000,24000)||!timestamp(row.created_at)||
      !artifacts.some(value=>value.actor_id===row.author&&value.id===row.artifact&&value.revision===row.version))throw Error('Invalid project edit proposal');
    return {id:row.id,author:row.author,artifact:row.artifact,version:row.version,proposer:row.proposer,replacement:row.replacement,created_at:row.created_at};
  });
  unique(edits,row=>row.id);unique(edits,row=>row.author+'/'+row.artifact+'/'+row.proposer);
  const result:ProjectBoardPage={workspace_id:workspace,actor_id:actor,boards,members,tasks,artifacts,edits,
    dependency_limit:16,execution_authorized:false,command_id:null,dependency_receipt:null,reused:null};
  if(command.action==='set_dependencies'){
    const receipt=record(value.dependency_receipt,['id','board','task','previous_revision','revision','dependencies','changed','created_at']);
    const dependencies=identities(receipt.dependencies,16);
    if(value.command_id!==command.command_id||typeof value.reused!=='boolean'||receipt.id!==command.command_id||receipt.board!==command.board||
      receipt.task!==command.item||receipt.previous_revision!==command.revision||!integer(receipt.previous_revision,2147483647)||
      !integer(receipt.revision,2147483647)||typeof receipt.changed!=='boolean'||receipt.revision!==receipt.previous_revision+Number(receipt.changed)||
      !sameIDs(dependencies,command.dependencies!)||dependencies.includes(command.item!)||!timestamp(receipt.created_at)||boards[0].revision<receipt.revision)throw Error('Dependency receipt differs from review');
    if(!value.reused){
      const original=before?.tasks?.find(row=>row.id===command.item),updated=tasks.find(row=>row.id===command.item);
      if(!before||before.workspace_id!==workspace||before.actor_id!==actor||before.boards.length!==1||before.boards[0].id!==command.board||
        before.boards[0].revision!==command.revision||!original?.can_edit_dependencies||!updated||!sameIDs(updated.dependencies,dependencies)||
        boards[0].revision!==receipt.revision||receipt.changed===sameIDs(original.dependencies,dependencies))throw Error('Dependency change is not confirmed');
    }
    result.command_id=value.command_id as string;result.reused=value.reused;
    result.dependency_receipt={id:receipt.id as string,board:receipt.board as string,task:receipt.task as string,previous_revision:receipt.previous_revision,
      revision:receipt.revision,dependencies,changed:receipt.changed,created_at:receipt.created_at};
    return result;
  }
  if(command.action==='read')return result;
  if(command.action==='create'){
    if(boards[0].name!==command.title||boards[0].revision!==1||boards[0].owner_id!==actor||!sameIDs(members,[actor])||tasks.length||artifacts.length||edits.length)throw Error('Project creation unconfirmed');
    return result;
  }
  if(!before||before.workspace_id!==workspace||before.actor_id!==actor||before.boards.length!==1||!before.members||!before.tasks||!before.artifacts||!before.edits)throw Error('Missing reviewed project');
  const old=before.boards[0],head=boards[0];
  if(old.id!==command.board||old.revision!==command.revision||head.revision!==old.revision+1||head.owner_id!==old.owner_id||
    head.name!==(command.action==='rename'?command.title:old.name))throw Error('Project revision unconfirmed');
  if(['rename','add','remove'].includes(command.action)&&old.owner_id!==actor)throw Error('Project owner required');
  const targetTask=before.tasks.find(row=>row.id===command.item),targetEdit=before.edits.find(row=>row.id===command.item);
  const targetArtifact=before.artifacts.find(row=>row.id===command.item&&row.actor_id===command.person);
  let expectedMembers=before.members,expectedTasks=before.tasks,expectedArtifacts=before.artifacts,expectedEdits=before.edits;
  switch(command.action){
    case 'add':
      if(!command.person||before.members.includes(command.person))throw Error('Invalid new project member');
      expectedMembers=[...before.members,command.person];break;
    case 'remove':
      if(!command.person||command.person===old.owner_id||!before.members.includes(command.person))throw Error('Invalid removed project member');
      expectedMembers=before.members.filter(value=>value!==command.person);
      expectedTasks=before.tasks.map(row=>row.assigned===command.person?{...row,assigned:old.owner_id}:row);
      expectedArtifacts=before.artifacts.filter(row=>row.actor_id!==command.person);
      expectedEdits=before.edits.filter(row=>row.author!==command.person&&row.proposer!==command.person);break;
    case 'task':{
      const added=tasks.filter(row=>!before.tasks!.some(old=>old.id===row.id));
      if(added.length!==1||added[0].title!==command.title||added[0].assigned!==command.person||added[0].state!=='planned'||added[0].due!==(command.due??null)||added[0].dependencies.length)throw Error('Task creation unconfirmed');
      expectedTasks=[...before.tasks,added[0]];break;
    }
    case 'move':case 'discard':
      if(!targetTask||(command.action==='discard'?!targetTask.can_discard:!targetTask.allowed_states.includes(command.state!)))throw Error('Task change not reviewed');
      expectedTasks=command.action==='discard'?before.tasks.filter(row=>row.id!==command.item):before.tasks.map(row=>row.id===command.item?{...row,state:command.state!}:row);break;
    case 'share':
      if(!source||source.workspace_id!==workspace||source.actor_id!==actor||source.id!==command.item||source.revision!==command.version)throw Error('Shared source not reviewed');
      expectedArtifacts=[...before.artifacts.filter(row=>!(row.actor_id===actor&&row.id===source.id)),source];
      expectedEdits=before.edits.filter(row=>!(row.author===actor&&row.artifact===source.id&&row.version!==source.revision));break;
    case 'withdraw':
      if(!targetArtifact||(targetArtifact.actor_id!==actor&&old.owner_id!==actor))throw Error('Shared version withdrawal not reviewed');
      expectedArtifacts=before.artifacts.filter(row=>artifactKey(row)!==artifactKey(targetArtifact));
      expectedEdits=before.edits.filter(row=>row.author!==targetArtifact.actor_id||row.artifact!==targetArtifact.id);break;
    case 'propose':{
      if(!targetArtifact||targetArtifact.actor_id===actor||targetArtifact.revision!==command.version)throw Error('Proposal source not reviewed');
      const added=edits.filter(row=>!before.edits!.some(old=>old.id===row.id));
      if(added.length!==1||added[0].author!==command.person||added[0].artifact!==command.item||added[0].version!==command.version||added[0].proposer!==actor||added[0].replacement!==command.replacement)throw Error('Edit proposal unconfirmed');
      expectedEdits=[...before.edits,added[0]];break;
    }
    case 'accept':{
      if(!targetEdit||targetEdit.author!==actor)throw Error('Author acceptance required');
      const original=before.artifacts.find(row=>row.actor_id===actor&&row.id===targetEdit.artifact&&row.revision===targetEdit.version);
      const saved=artifacts.find(row=>row.actor_id===actor&&row.id===targetEdit.artifact);
      if(!original||!saved||saved.revision!==original.revision+1||saved.project!==original.project||saved.title!==original.title||
        saved.content.studio!==original.content.studio||saved.content.text!==targetEdit.replacement)throw Error('Accepted artifact version unconfirmed');
      expectedArtifacts=before.artifacts.map(row=>artifactKey(row)===artifactKey(original)?saved:row);
      expectedEdits=before.edits.filter(row=>row.author!==actor||row.artifact!==original.id);break;
    }
    case 'dismiss':
      if(!targetEdit||(targetEdit.author!==actor&&targetEdit.proposer!==actor))throw Error('Proposal dismissal not reviewed');
      expectedEdits=before.edits.filter(row=>row.id!==command.item);break;
  }
  if(!sameIDs(members,expectedMembers)||!sameRows(tasks,expectedTasks,row=>row.id,sameTask)||
    !sameRows(artifacts,expectedArtifacts,artifactKey,sameArtifact)||!sameRows(edits,expectedEdits,row=>row.id,sameEdit))throw Error('Project change snapshot differs from review');
  return result;
}
