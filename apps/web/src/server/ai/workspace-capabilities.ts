import 'server-only';
import { approvalsAvailable } from './python-approvals';
import { workflowsAvailable } from './python-workflows';
import { knowledgeMode } from './python-knowledge';
import { localMode } from './python-local';
import { geminiChatAvailable } from './python-gemini-chat';
import { offlineUiEnabled } from './python-offline';

// Presentation only. Never use these labels for authorization or dispatch.
export function workspaceCapabilities(): Record<string,string> {
  const labels:Record<string,string>={};
  const local=localMode();
  if (!approvalsAvailable()) labels['/app/approvals']='Disabled';
  if (!workflowsAvailable()) {
    labels['/app/workflows']='Designer';
    labels['/app/media']='On device';
  }
  if (!knowledgeMode()) labels['/app/knowledge']='Lifecycle';
  if (!local && !geminiChatAvailable()) {
    if (!offlineUiEnabled()) labels['/app/agents']='Builder';
    labels['/app/agent-teams']='Builder';
  }
  if (!local) {
    for (const name of ['documents','research','coding','creative']) labels['/app/'+name]='Editor';
    labels['/app/data']='Statistics';
  }
  return labels;
}
