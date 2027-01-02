import './assets/styles/monitor.css'

import { getCurrentWindow } from '@tauri-apps/api/window'
import { createRoot } from 'react-dom/client'

import { TrafficMonitor } from '@/components/home/traffic-monitor'

const root = createRoot(document.getElementById('root')!)
root.render(<TrafficMonitor />)
void getCurrentWindow().onCloseRequested(() => root.unmount())
