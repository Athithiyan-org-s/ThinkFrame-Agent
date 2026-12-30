import type { ReactNode } from 'react';
import styles from './workspace.module.css';

export default async function ModuleLayout({children,params}: {
  children: ReactNode; params: Promise<{module:string}>;
}) {
  const {module} = await params;
  if (module==='chat'||module==='compare') return children;
  return <div className={styles.workspace}>{children}</div>;
}
