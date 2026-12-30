import { workflowProxy } from '@/server/ai/python-workflows';
export function POST(request: Request) {
  return workflowProxy(request, false);
}
