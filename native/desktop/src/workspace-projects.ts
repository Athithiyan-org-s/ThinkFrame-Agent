import {confirmedProjectBoard,confirmedProjectLibrary,projectDate,projectText,projectUUID,
  type ProjectArtifact,type ProjectBoardAction,type ProjectBoardCommand,type ProjectBoardPage,type ProjectEdit,
  type ProjectInfo,type ProjectLibraryCommand,type ProjectTask} from './project-board-contracts';

type Review={command:ProjectBoardCommand;before?:ProjectBoardPage;source?:ProjectArtifact;title:string;explanation:string;facts:[string,string][]};
type Unconfirmed={board:string;action:ProjectBoardAction;revision?:number;command_id?:string};
type Flight={epoch:number;change?:Unconfirmed};
function text(parent:HTMLElement,value:string,tag='p'){const element=document.createElement(tag);element.textContent=value;parent.append(element);return element;}
function disclosure(parent:HTMLElement,title:string){const element=document.createElement('details');parent.append(element);text(element,title,'summary');return element;}

export function workspaceProjects(parent:HTMLElement,workspace:string,actor:string,
  bridge:(command:ProjectBoardCommand|ProjectLibraryCommand)=>Promise<unknown>,isCurrent:()=>boolean){
  let page:ProjectBoardPage|undefined,library:ProjectArtifact[]=[];
  let libraryQuery:ProjectLibraryCommand|undefined,review:Review|undefined,unconfirmed:Unconfirmed|undefined;
  let editingTask:string|undefined,chosenDependencies=new Set<string>();
  let busy=false,disposed=false,epoch=0,flight:Flight|undefined;
  const panel=document.createElement('fieldset');parent.append(panel);
  const notice=text(parent,'');notice.setAttribute('role','status');notice.setAttribute('aria-live','polite');
  const reviewPanel=document.createElement('section');parent.append(reviewPanel);
  const inScope=()=>!disposed&&panel.isConnected&&isCurrent();
  const current=()=>inScope()&&document.visibilityState==='visible';
  const writable=(board:ProjectInfo)=>board.revision<2147483647;

  function button(node:HTMLElement,label:string,action:()=>void|Promise<void>,enabled=true){
    const element=document.createElement('button');element.type='button';element.textContent=label;element.disabled=!enabled;
    element.onclick=()=>{if(current()&&!busy&&enabled)void action();};node.append(element);return element;
  }
  function discardReview(){review=undefined;reviewPanel.replaceChildren();}
  function input(node:HTMLElement,label:string,value:string,multiline:true,maximum?:number):HTMLTextAreaElement;
  function input(node:HTMLElement,label:string,value?:string,multiline?:false,maximum?:number):HTMLInputElement;
  function input(node:HTMLElement,label:string,value='',multiline=false,maximum?:number){
    const element=multiline?document.createElement('textarea'):document.createElement('input');
    element.value=value;element.autocomplete='off';element.spellcheck=false;
    if(maximum!==undefined)element.maxLength=maximum;
    element.addEventListener('input',discardReview);text(node,label,'label').append(element);return element;
  }
  function artifactDetails(node:HTMLElement,row:ProjectArtifact){
    text(node,row.project+' / '+row.title,'h4');text(node,row.content.studio+' · Version '+row.revision+' · Saved '+row.created_at);
    text(node,'Author '+row.actor_id+' · Artifact '+row.id);text(node,row.content.text,'pre');
  }
  function selectedBoard(){return page?.members&&page.boards.length===1?page.boards[0]:undefined;}
  function matchingBoard(snapshot:ProjectBoardPage|undefined){
    return snapshot!==undefined&&page===snapshot&&snapshot.members!==null&&snapshot.boards.length===1;
  }
  function change(board:ProjectInfo,action:ProjectBoardAction,fields:Partial<Omit<ProjectBoardCommand,'operation'|'kind'|'action'|'board'|'revision'|'consent'>>={}):ProjectBoardCommand{
    return {operation:'board',kind:'artifact',action,board:board.id,revision:board.revision,consent:true,...fields};
  }
  function changedNotice(command:ProjectBoardCommand,result:ProjectBoardPage){
    if(command.action==='set_dependencies')return 'Exact dependency command receipt confirmed'+(result.reused?' from its retained history':'')+'. The displayed board is current server state and may differ from the historical receipt.';
    if(command.action==='delete')return 'The backend confirmed board deletion. Private artifact versions remain in their authors’ libraries.';
    if(command.action==='create')return 'The backend confirmed the new board at revision 1.';
    if(command.action==='accept')return 'The backend confirmed the author’s new private artifact version and updated board link. The displayed board is the returned server snapshot.';
    return 'The backend confirmed this change at board revision '+result.boards[0].revision+'. The displayed data is the returned server snapshot.';
  }
  async function send(command:ProjectBoardCommand|ProjectLibraryCommand,exact?:Review){
    if(!current()||busy)return;
    const mutation=command.operation==='board'&&!['list','read'].includes(command.action);
    if(command.operation==='board'&&mutation&&(!exact||review!==exact||exact.command!==command||command.action!=='create'&&!matchingBoard(exact.before)))return;
    const request:Flight={epoch:++epoch,...(mutation&&command.operation==='board'?{change:{board:command.board!,action:command.action,revision:command.revision,command_id:command.command_id}}:{})};
    flight=request;busy=true;panel.disabled=true;reviewPanel.querySelectorAll('button,input').forEach(node=>(node as HTMLButtonElement|HTMLInputElement).disabled=true);
    notice.textContent=mutation?'Submitting the exact reviewed change once…':'Reading current project data…';
    discardReview();
    try{
      const raw=await bridge(command);
      if(!current()||epoch!==request.epoch)return;
      if(command.operation==='board'){
        const result=confirmedProjectBoard(raw,workspace,actor,command,exact?.before,exact?.source);
        page=result;library=[];libraryQuery=undefined;editingTask=undefined;chosenDependencies.clear();
        render();notice.textContent=mutation?changedNotice(command,result):
          command.action==='list'?'Current visible projects loaded. Open a board to inspect tasks, participants and shared versions.':
          'Current board revision loaded. Reading it does not confirm the outcome of an earlier unconfirmed request.';
      }else{
        library=confirmedProjectLibrary(raw,workspace,actor,command);libraryQuery=command;
        render();notice.textContent='Private saved versions loaded for this actor. Inspect an exact version before sharing it with the board.';
      }
    }catch{
      if(inScope()&&epoch===request.epoch){
        if(request.change)unconfirmed=request.change;
        page=undefined;library=[];libraryQuery=undefined;editingTask=undefined;chosenDependencies.clear();discardReview();render();
        notice.textContent=mutation?'Change outcome unconfirmed. Read the affected board or all projects before another decision. No mutation was retried.':
          'Project data is unavailable or access changed. Reload current projects. Private data and pending confirmations were cleared.';
      }
    }finally{
      if(flight===request){flight=undefined;busy=false;if(inScope()){panel.disabled=document.visibilityState!=='visible';reviewPanel.querySelectorAll('button,input').forEach(node=>(node as HTMLButtonElement|HTMLInputElement).disabled=false);}}
    }
  }
  const loadList=()=>send({operation:'board',kind:'artifact',action:'list'});
  const loadBoard=(id:string)=>send({operation:'board',kind:'artifact',action:'read',board:id});
  const browse=(offset=0,id?:string)=>send({operation:id?'history':'browse',kind:'artifact',offset,...(id?{id}:{})});

  function prepare(command:ProjectBoardCommand,title:string,explanation:string,facts:[string,string][],source?:ProjectArtifact){
    if(!current()||busy)return;
    const before=command.action==='create'?undefined:page;
    if(command.action!=='create'&&(!before?.members||before.boards.length!==1||before.boards[0].id!==command.board||before.boards[0].revision!==command.revision||!['delete','set_dependencies'].includes(command.action)&&!writable(before.boards[0])))return;
    const exact:Review={command:Object.freeze({...command}),before,source,title,explanation,facts};
    review=exact;reviewPanel.replaceChildren();
    const heading=text(reviewPanel,title,'h3');heading.tabIndex=-1;
    text(reviewPanel,'Actor '+actor+' · Workspace '+workspace);text(reviewPanel,'Board '+command.board+(command.revision===undefined?' · New identity':' · Reviewed revision '+command.revision));
    if(command.command_id)text(reviewPanel,'Dependency command '+command.command_id);
    if(before?.boards[0])text(reviewPanel,before.boards[0].name+' · Owner '+before.boards[0].owner_id);
    text(reviewPanel,explanation);
    for(const [label,value] of facts){text(reviewPanel,label,'h4');text(reviewPanel,value,'pre');}
    if(source)artifactDetails(reviewPanel,source);
    if(command.action==='share'||command.action==='accept')text(reviewPanel,'This saved text, title and project label become visible to current and future board members. Copies already made may remain after a link is withdrawn.');
    if(before&&(command.action==='add'||command.action==='remove'||command.action==='share'||command.action==='accept'))text(reviewPanel,'Current members: '+before.members!.join(', '));
    text(reviewPanel,'This change does not run a model or tool and does not transfer execution grants or credentials.');
    const consent=document.createElement('input');consent.type='checkbox';text(reviewPanel,'I confirm this exact board, revision, content and change','label').prepend(consent);
    const confirm=button(reviewPanel,'Confirm reviewed change',async()=>{
      if(review!==exact||!consent.checked)return;consent.checked=false;confirm.disabled=true;await send(exact.command,exact);
    });
    confirm.disabled=true;consent.onchange=()=>{confirm.disabled=!consent.checked;};
    button(reviewPanel,'Keep current board',discardReview);notice.textContent='Review the exact change below. Nothing has been submitted.';heading.focus();
  }

  function projectList(){
    const create=document.createElement('section');panel.append(create);text(create,'Create a project board','h4');
    const name=input(create,'Project name','',false,80);
    button(create,'Review new project',()=>{
      if(!projectText(name.value,80)){notice.textContent='Enter a project name of 1–80 characters.';return;}
      prepare({operation:'board',kind:'artifact',action:'create',board:crypto.randomUUID(),title:name.value,consent:true},
        'Create this project board','The board starts with you as its owner and only member.',[['Project name',name.value]]);
    },Boolean(page)&&page!.boards.length<100);
    if(page?.boards.length===100)text(create,'The visible project list has reached its 100-board bound. The backend checks total workspace capacity before creation.');
    if(!page)return;
    if(!page.boards.length)text(panel,'No current projects are visible to this account.');
    for(const board of page.boards){
      const entry=document.createElement('article');panel.append(entry);text(entry,board.name,'h4');
      text(entry,'Revision '+board.revision+' · Owner '+(board.owner_id===actor?'you':board.owner_id));text(entry,'Board '+board.id);
      button(entry,'Open '+board.name,()=>loadBoard(board.id));
    }
  }

  function administration(board:ProjectInfo,members:string[]){
    const section=disclosure(panel,'Manage project membership and ownership');
    text(section,'Owner '+board.owner_id+' · '+members.length+' of 25 member slots');
    for(const person of members)text(section,person+(person===board.owner_id?' · owner':person===actor?' · you':''));
    if(board.owner_id!==actor){text(section,'The board owner manages its name, members and deletion. Current backend workspace policy still applies to every request.');return;}
    const name=input(section,'Project name',board.name,false,80);
    button(section,'Review rename',()=>{
      if(!projectText(name.value,80)||name.value===board.name){notice.textContent='Enter a different project name of 1–80 characters.';return;}
      prepare(change(board,'rename',{title:name.value}),'Rename this project','The current board identity and membership stay the same.',[['Current name',board.name],['New name',name.value]]);
    },writable(board));
    const person=input(section,'Known active workspace member UUID','',false,36);
    button(section,'Review member access',()=>{
      const id=person.value.trim().toLowerCase();
      if(!projectUUID(id)||members.includes(id)){notice.textContent='Enter an eligible workspace member UUID that is not already on this board.';return;}
      prepare(change(board,'add',{person:id}),'Add this project member','The backend rechecks active workspace membership. This person will see board tasks and all shared artifact versions.',[['New member',id]]);
    },writable(board)&&members.length<25);
    for(const id of members.filter(value=>value!==board.owner_id))button(section,'Review removal of '+id,()=>{
      prepare(change(board,'remove',{person:id}),'Remove this project member','Remove their board access and shared artifact links. Tasks assigned to them return to the owner; private original versions remain with their authors.',[['Member',id]]);
    },writable(board));
    button(section,'Review board deletion',()=>prepare(change(board,'delete'),'Delete this project board',
      'Delete the board, its tasks, proposals and sharing links. Authors retain their private library versions.',[['Board name',board.name]]));
  }

  function tasks(board:ProjectInfo,snapshot:ProjectBoardPage){
    const section=document.createElement('section');panel.append(section);text(section,'Project tasks','h4');
    text(section,(snapshot.tasks?.length??0)+' of 100 tasks. These planning states do not start agent or tool execution.');
    const title=input(section,'New task title','',false,200),due=input(section,'Optional due date');
    due.type='date';const assignee=document.createElement('select');
    for(const id of snapshot.members!)assignee.add(new Option(id===actor?'Me · '+id:id,id));
    assignee.value=actor;assignee.onchange=discardReview;text(section,'Assign to a current project member','label').append(assignee);
    button(section,'Review new task',()=>{
      if(!projectText(title.value,200)||due.value&&!projectDate(due.value)){notice.textContent='Enter a task title of 1–200 characters and an optional valid calendar date.';return;}
      prepare(change(board,'task',{title:title.value,person:assignee.value,...(due.value?{due:due.value}:{})}),
        'Create this assigned task','Create a planned task in this board at its reviewed revision.',[['Title',title.value],['Assigned member',assignee.value],['Due date',due.value||'None']]);
    },writable(board)&&snapshot.tasks!.length<100);
    if(!snapshot.tasks!.length)text(section,'No tasks have been recorded.');
    for(const task of snapshot.tasks!){
      const entry=document.createElement('article');section.append(entry);text(entry,task.title,'h5');
      text(entry,task.state+' · Assigned '+(task.assigned===actor?'to you':task.assigned)+' · Due '+(task.due??'none'));text(entry,'Task '+task.id);
      dependencyState(entry,board,task,snapshot);taskActions(entry,board,task);
    }
  }
  function taskActions(entry:HTMLElement,board:ProjectInfo,task:ProjectTask){
    for(const state of task.allowed_states)button(entry,'Review move to '+state,()=>{
      prepare(change(board,'move',{item:task.id,state}),'Move this task','The backend checks current assignee or board ownership before changing the task.',
        [['Task',task.title+' · '+task.id],['Assigned member',task.assigned],['State',task.state+' → '+state],['Due date',task.due??'None']]);
    },writable(board));
    if(task.can_discard)button(entry,'Review task discard',()=>prepare(change(board,'discard',{item:task.id}),'Discard this task','Remove this task from the board.',
      [['Task',task.title+' · '+task.id],['Assigned member',task.assigned],['Current state',task.state]]),writable(board));
  }
  function taskLabel(snapshot:ProjectBoardPage,id:string){
    const row=snapshot.tasks!.find(value=>value.id===id);
    return row?row.title+' · '+row.state+' · '+id:'Unavailable prerequisite · '+id;
  }
  function dependencyState(entry:HTMLElement,board:ProjectInfo,task:ProjectTask,snapshot:ProjectBoardPage){
    const reason={dependencies_incomplete:'Prerequisites are incomplete',dependency_unavailable:'A prerequisite or ancestor is unavailable',dependency_cycle:'The backend reported a dependency cycle'};
    text(entry,'Dependency readiness: '+task.readiness+(task.dependency_reason?' · '+reason[task.dependency_reason]:''));
    if(task.dependencies.length)text(entry,'Direct prerequisites\n'+task.dependencies.map(id=>taskLabel(snapshot,id)).join('\n'),'pre');
    else text(entry,'No direct prerequisites.');
    if(task.blocked_by.length)text(entry,'Blocking direct prerequisites\n'+task.blocked_by.map(id=>taskLabel(snapshot,id)).join('\n'),'pre');
    if(task.missing_dependencies.length)text(entry,'Missing prerequisite identities are retained as blockers until explicitly reviewed and removed.');
    if(task.dependents.length)text(entry,'Direct dependent tasks\n'+task.dependents.map(id=>taskLabel(snapshot,id)).join('\n'),'pre');
    if(task.reopen_blocked_by.length)text(entry,'Active or completed descendants blocking reopening or dependency edits\n'+task.reopen_blocked_by.map(id=>taskLabel(snapshot,id)).join('\n'),'pre');
    if(!task.allowed_states.length)text(entry,'No state transition is currently permitted by the backend.');
    if(task.can_edit_dependencies){
      button(entry,editingTask===task.id?'Close prerequisite editor':'Edit prerequisites',()=>{
        editingTask=editingTask===task.id?undefined:task.id;chosenDependencies=new Set(editingTask?task.dependencies:[]);render();
      });
      if(editingTask===task.id){
        const editor=document.createElement('section');entry.append(editor);text(editor,'Review up to '+snapshot.dependency_limit+' direct prerequisites','h5');
        text(editor,'Select existing tasks in this board. The backend checks cycles, current assignee or owner authority, task state and active descendants before accepting the exact set.');
        const candidates=[...new Set([...snapshot.tasks!.map(row=>row.id),...task.dependencies])].filter(id=>id!==task.id).sort();
        const count=text(editor,''),choices:{id:string;available:boolean;input:HTMLInputElement}[]=[];
        const update=()=>{count.textContent=chosenDependencies.size+' of '+snapshot.dependency_limit+' selected';
          for(const choice of choices)choice.input.disabled=!chosenDependencies.has(choice.id)&&(!choice.available||chosenDependencies.size>=snapshot.dependency_limit);};
        for(const id of candidates){
          const check=document.createElement('input');check.type='checkbox';check.checked=chosenDependencies.has(id);
          const available=snapshot.tasks!.some(row=>row.id===id);choices.push({id,available,input:check});
          text(editor,taskLabel(snapshot,id),'label').prepend(check);
          check.onchange=()=>{discardReview();if(check.checked)chosenDependencies.add(id);else chosenDependencies.delete(id);update();};
        }
        update();
        button(editor,'Review this exact prerequisite set',()=>{
          const dependencies=[...chosenDependencies].sort();
          if(dependencies.length>snapshot.dependency_limit||dependencies.some(id=>!snapshot.tasks!.some(row=>row.id===id))){
            notice.textContent='Remove unavailable prerequisite identities explicitly before submitting a new set. No missing dependency was removed automatically.';return;
          }
          prepare(change(board,'set_dependencies',{item:task.id,command_id:crypto.randomUUID(),dependencies}),
            'Set these exact task prerequisites','This records planning dependencies only. It does not start tasks, execute a workflow or authorize any model, tool or external action.',
            [['Task',task.title+' · '+task.id],['Current prerequisites',task.dependencies.map(id=>taskLabel(snapshot,id)).join('\n')||'None'],
             ['Reviewed replacement set',dependencies.map(id=>taskLabel(snapshot,id)).join('\n')||'None']]);
        });
      }
    }
  }

  function privateVersions(board:ProjectInfo,snapshot:ProjectBoardPage){
    const section=disclosure(panel,'Share one of my private saved versions');
    text(section,'Select an existing artifact version from any of the five studios. This sharing view keeps the private library version intact and requires a separate exact-version confirmation.');
    button(section,'Browse my latest versions',()=>browse());
    if(!libraryQuery)return;
    section.open=true;text(section,libraryQuery.operation==='history'?'Version history for '+libraryQuery.id:'Latest private versions');
    text(section,'Page '+(libraryQuery.offset/30+1)+' · Up to 30 versions');
    if(!library.length)text(section,'No saved versions on this page.');
    for(const row of library){
      const entry=disclosure(section,row.project+' / '+row.title+' · v'+row.revision);artifactDetails(entry,row);
      if(libraryQuery.operation!=='history')button(entry,'Choose a historical version',()=>browse(0,row.id));
      const shared=snapshot.artifacts!.find(value=>value.actor_id===actor&&value.id===row.id);
      if(shared?.revision===row.revision)text(entry,'This exact version is already shared on the board.');
      else button(entry,shared?'Review replacing shared version '+shared.revision:'Review sharing this version',()=>{
        prepare(change(board,'share',{item:row.id,version:row.revision}),'Share this exact saved version',
          shared?'Replace the current board link with this reviewed version. Proposals against a different linked version will close.':'Add a link to this private saved version for all current and future board members.',
          [['Destination board',board.name+' · '+board.id],['Previous shared version',shared?String(shared.revision):'None']],row);
      },writable(board)&&snapshot.artifacts!.length<20);
    }
    const query=libraryQuery;
    if(query.offset>0)button(section,'Previous private versions',()=>browse(query.offset-30,query.id));
    const maximum=query.operation==='history'?300:30000;
    if(library.length===30&&query.offset<maximum)button(section,'Next private versions',()=>browse(query.offset+30,query.id));
    if(snapshot.artifacts!.length>=20)text(section,'This board has reached its 20 shared-version limit. Withdraw a link before requesting another share.');
  }

  function proposal(entry:HTMLElement,board:ProjectInfo,row:ProjectArtifact,edit:ProjectEdit){
    const section=disclosure(entry,'Replacement proposed by '+edit.proposer);text(section,'Proposal '+edit.id+' · '+edit.created_at);
    text(section,'Reviewed original version '+edit.version);text(section,edit.replacement,'pre');
    if(edit.author===actor)button(section,'Review author acceptance',()=>prepare(change(board,'accept',{item:edit.id}),
      'Accept and share this replacement','Ask the backend to save this exact replacement as your next private version and link it on the board. Other proposals against the previous version close. The private library must still be at the reviewed source revision.',
      [['Proposal',edit.id],['Proposer',edit.proposer],['Original version '+row.revision,row.content.text],['Replacement text',edit.replacement]],row),writable(board)&&row.revision<100);
    button(section,edit.author===actor?'Review proposal rejection':'Review withdrawal of my proposal',()=>prepare(change(board,'dismiss',{item:edit.id}),
      edit.author===actor?'Reject this replacement proposal':'Withdraw this replacement proposal','Remove this proposal without changing the saved or shared artifact.',
      [['Proposal',edit.id],['Artifact',edit.artifact+' · v'+edit.version],['Proposer',edit.proposer],['Replacement text',edit.replacement]]),writable(board));
  }
  function sharedVersions(board:ProjectInfo,snapshot:ProjectBoardPage){
    const section=document.createElement('section');panel.append(section);text(section,'Shared artifact versions','h4');
    text(section,snapshot.artifacts!.length+' of 20 shared links · '+snapshot.edits!.length+' visible proposals. Titles and artifact text are untrusted content; reading them grants no execution permission.');
    if(!snapshot.artifacts!.length)text(section,'No artifact versions are shared on this board.');
    for(const row of snapshot.artifacts!){
      const entry=disclosure(section,row.title+' · v'+row.revision+' · '+(row.actor_id===actor?'your artifact':row.actor_id));artifactDetails(entry,row);
      const edits=snapshot.edits!.filter(value=>value.author===row.actor_id&&value.artifact===row.id&&value.version===row.revision);
      for(const edit of edits)proposal(entry,board,row,edit);
      if(row.actor_id!==actor&&!edits.some(value=>value.proposer===actor)){
        const draft=input(entry,'Proposed replacement text',row.content.text,true,24000);draft.rows=8;
        text(entry,'A proposal is sent to the original author for review. Maximum 12,000 characters and 24,000 UTF-8 bytes; no saved version changes until the author accepts.');
        button(entry,'Review replacement proposal',()=>{
          if(!projectText(draft.value,12000,24000)||draft.value===row.content.text){notice.textContent='Enter different replacement text within the proposal character and UTF-8 byte bounds.';return;}
          prepare(change(board,'propose',{item:row.id,person:row.actor_id,version:row.revision,replacement:draft.value}),
            'Propose this exact replacement','The original author and you can inspect this proposal. Only the original author can accept and share a new version.',
            [['Author',row.actor_id],['Artifact',row.id+' · v'+row.revision],['Original text',row.content.text],['Proposed replacement',draft.value]]);
        },writable(board)&&snapshot.edits!.length<12);
      }
      if(row.actor_id===actor||board.owner_id===actor)button(entry,'Review shared-link withdrawal',()=>prepare(change(board,'withdraw',{item:row.id,person:row.actor_id}),
        'Withdraw this shared artifact link','Remove this version from the board and close its proposals. The private original and any copies already made remain with their owners.',
        [['Author',row.actor_id],['Artifact',row.id+' · v'+row.revision]],row),writable(board));
    }
    text(section,'Only proposals involving this account are returned. The backend also checks the board’s total 12-proposal capacity.');
  }

  function render(){
    if(!inScope())return;panel.replaceChildren();discardReview();
    text(panel,'Project boards','legend');text(panel,'Actor '+actor+' · Workspace '+workspace);
    text(panel,'Collaborate on assigned tasks and exact saved artifact versions. Board membership, author ownership and each revision are checked by the existing backend.');
    button(panel,'Reload all projects',loadList);
    if(unconfirmed){
      const pending=unconfirmed,section=document.createElement('section');panel.append(section);text(section,'Earlier change remains unconfirmed','h4');
      text(section,pending.action+' · Board '+pending.board+(pending.revision===undefined?'':' · Reviewed revision '+pending.revision));
      text(section,pending.command_id?'Dependency command '+pending.command_id+'. Its exact historical receipt has not been confirmed in this view. Read current board state before another decision.':
        'This operation returns an atomic board snapshot, not a separate historical command receipt. Read current state before deciding whether to make another change.');
      text(section,'The original mutation is never retried automatically.');
      button(section,'Read the affected board',()=>loadBoard(pending.board));
      if(page)button(section,'Dismiss this local unconfirmed-action notice',()=>{unconfirmed=undefined;render();});
    }
    const board=selectedBoard();
    if(!page){text(panel,'Reload projects to read current membership and board revisions.');}
    else if(board){
      text(panel,board.name,'h3');text(panel,'Board '+board.id+' · Revision '+board.revision);
      text(panel,'Dependency limit '+page.dependency_limit+' per task. Execution is not authorized by project planning.');
      if(page.dependency_receipt){const receipt=page.dependency_receipt,section=disclosure(panel,'Confirmed dependency command receipt');
        text(section,'Command '+receipt.id+' · Task '+receipt.task+' · '+receipt.created_at);
        text(section,'Accepted revision '+receipt.previous_revision+' → '+receipt.revision+' · '+(receipt.changed?'Dependencies changed':'Exact no-op'));
        text(section,'Accepted prerequisites\n'+(receipt.dependencies.join('\n')||'None'),'pre');
        text(section,page.reused?'This is a retained historical receipt. The current board below may have changed, and the task may have been deleted.':'The exact dependency command was accepted. Current task readiness and allowed transitions are shown below.');
      }
      button(panel,'Refresh this board',()=>loadBoard(board.id));
      if(!writable(board))text(panel,'This board has reached the backend revision ceiling. Inspection, exact dependency no-ops and owner-reviewed deletion remain available; other changes require revision capacity.');
      administration(board,page.members!);tasks(board,page);privateVersions(board,page);sharedVersions(board,page);
    }else projectList();
    panel.disabled=busy||document.visibilityState!=='visible';
  }
  function visibility(){
    if(!inScope())return;
    if(document.visibilityState!=='visible'){
      if(flight?.change)unconfirmed=flight.change;
      ++epoch;page=undefined;library=[];libraryQuery=undefined;editingTask=undefined;chosenDependencies.clear();discardReview();render();
      notice.textContent='Private board content and pending confirmations were cleared while the window was inactive. Reload current state when you return.';
    }else{render();notice.textContent=busy?'Waiting for the previous request to finish. It will not restore an inactive snapshot.':'Reload projects before reviewing another change.';}
  }
  function dispose(){
    if(disposed)return;disposed=true;++epoch;document.removeEventListener('visibilitychange',visibility);window.removeEventListener('pagehide',dispose);observer.disconnect();
    page=undefined;library=[];libraryQuery=undefined;review=undefined;unconfirmed=undefined;editingTask=undefined;chosenDependencies.clear();panel.replaceChildren();reviewPanel.replaceChildren();notice.textContent='';
  }
  const observer=new MutationObserver(()=>{if(!panel.isConnected||!isCurrent())dispose();});
  document.addEventListener('visibilitychange',visibility);window.addEventListener('pagehide',dispose);observer.observe(document.body,{childList:true,subtree:true});
  if(!projectUUID(workspace)||!projectUUID(actor)){dispose();return;}
  render();void loadList();
}
