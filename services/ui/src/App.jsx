import React, { useState, useEffect, useRef, useCallback } from 'react'
import { Login, ForcedPasswordChange, Connecting } from './Login'
import { PasswordForm } from './PasswordForm'
import { CreatePeerModal, RenamePeerModal, LimitModal, OptionsModal } from './Modals'
import { api, getJSON, getHealth, download, setAuthErrorHandler } from './api'
import {
    formatBytes, formatTime, peerUsage, limitPercent, filterPeers, recentHandshakes, expiresIn, routesText
} from './lib'
import {
    Shield, Users, Activity, LogOut, Settings, Globe, BarChart3,
    Wifi, AlertTriangle, CheckCircle, Clock, RefreshCw, Plus,
    Eye, Trash2, Download, Lock, Server, Zap, Network,
    Play, Pause, Edit2, TrendingUp, Gauge, RotateCcw
} from 'lucide-react'

const PEERS_INTERVAL = 10000
const STATS_INTERVAL = 5000

// Runs fn now, then every ms, and stops while the tab is hidden.
function usePolling(fn, ms, enabled) {
    useEffect(() => {
        if (!enabled) return
        const tick = () => { if (!document.hidden) fn() }
        tick()
        const timer = setInterval(tick, ms)
        document.addEventListener('visibilitychange', tick)
        return () => {
            clearInterval(timer)
            document.removeEventListener('visibilitychange', tick)
        }
    }, [fn, ms, enabled])
}

function App() {
    // checking -> offline | out | change (new password required) | in
    const [session, setSession] = useState('checking')
    const sessionRef = useRef(session)
    const [loginError, setLoginError] = useState('')
    const [peers, setPeers] = useState([])
    const [subnetStats, setSubnetStats] = useState(null)
    const [activeTab, setActiveTab] = useState('dashboard')
    const [health, setHealth] = useState(null)
    const [systemStats, setSystemStats] = useState(null)
    const [modal, setModal] = useState(null)

    const go = useCallback((next) => {
        sessionRef.current = next
        setSession(next)
    }, [])

    useEffect(() => {
        setAuthErrorHandler((err) => {
            if (err.passwordChangeRequired) return go('change')
            if (sessionRef.current === 'in' || sessionRef.current === 'change') setLoginError('Your session has ended. Please log in again.')
            setModal(null)
            go('out')
        })
    }, [go])

    const refresh = useCallback(async () => {
        getHealth().then(setHealth)
        try {
            const data = await getJSON('/peers')
            setPeers(data.peers || [])
            // A late answer must not reopen a session that was closed in the meantime
            if (sessionRef.current === 'checking' || sessionRef.current === 'offline') go('in')
        } catch (err) {
            if (sessionRef.current === 'checking' && err.status !== 401) go(err.offline ? 'offline' : 'out')
        }
        if (sessionRef.current === 'in') {
            getJSON('/network/stats').then(setSubnetStats).catch(() => { })
        }
    }, [go])

    const refreshStats = useCallback(() => {
        getJSON('/system/stats').then(setSystemStats).catch(() => setSystemStats(null))
    }, [])

    usePolling(refresh, PEERS_INTERVAL, session !== 'out' && session !== 'change')
    usePolling(refreshStats, STATS_INTERVAL, session === 'in')

    const handleLogin = async (username, password) => {
        setLoginError('')
        try {
            const data = await (await api('/login', { method: 'POST', body: { username, password } })).json()
            go(data.must_change_password ? 'change' : 'in')
        } catch (err) {
            setLoginError(err.message)
        }
    }

    const handleLogout = async () => {
        try {
            await api('/logout', { method: 'POST' })
        } catch (err) {
            // The session cookie is HttpOnly: only the server can end the session
            if (err.status !== 401) return alert(`You are still logged in. ${err.message}`)
        }
        setLoginError('')
        setPeers([])
        setModal(null)
        go('out')
    }

    // Confirm, call the API, show the reason if it fails, reload the list
    const peerAction = async (question, path, options) => {
        if (!confirm(question)) return
        try {
            await api(path, options)
        } catch (err) {
            alert(err.message)
        }
        refresh()
    }

    const peerActions = {
        onRefresh: refresh,
        onOpenCreate: () => setModal({ type: 'create' }),
        onRename: (peer) => setModal({ type: 'rename', peer }),
        onOptions: (peer) => setModal({ type: 'options', peer }),
        onSetLimit: (peer) => setModal({ type: 'limit', peer }),
        onDelete: (peer) => peerAction(`Delete peer "${peer.name}"? This action cannot be undone.`, `/peers/${peer.id}`, { method: 'DELETE' }),
        onToggle: (peer) => peerAction(`${peer.disabled ? 'Enable' : 'Disable'} peer "${peer.name}"?`, `/peers/${peer.id}`, { method: 'PUT', body: { disabled: !peer.disabled } }),
        onResetUsage: (peer) => peerAction(`Reset the data usage of "${peer.name}" to 0?`, `/peers/${peer.id}/reset-usage`, { method: 'POST' }),
        onDownload: (peer) => download(`/peers/config?id=${peer.id}`, `${peer.name}.conf`).catch(err => alert(err.message))
    }

    if (session === 'checking' || session === 'offline') return <Connecting offline={session === 'offline'} />
    if (session === 'out') return <Login onLogin={handleLogin} error={loginError} />
    if (session === 'change') return <ForcedPasswordChange onDone={() => go('in')} onLogout={handleLogout} />

    const apiStatus = !health ? 'warn' : health.live && health.ready ? 'ok' : 'fail'

    return (
        <div className="bg-base" style={{ minHeight: '100vh' }}>
            <nav className="navbar">
                <div className="navbar-inner">
                    <div className="navbar-brand">
                        <Shield size={22} className="text-accent" />
                        <span className="navbar-brand-name">SAMNET<span className="navbar-brand-accent">WG</span></span>
                    </div>

                    <div className="navbar-nav">
                        {[
                            ['dashboard', 'Dashboard', Activity],
                            ['peers', 'Peers', Users],
                            ['observability', 'Observability', BarChart3],
                            ['ddns', 'DDNS', Globe],
                            ['settings', 'Settings', Settings]
                        ].map(([tab, title, Icon]) => (
                            <NavButton key={tab} icon={<Icon size={16} />} active={activeTab === tab} onClick={() => setActiveTab(tab)} title={title} />
                        ))}
                    </div>

                    <div className="navbar-end">
                        <StatusIndicator label="API" status={apiStatus} />
                        <button onClick={handleLogout} className="nav-link" title="Logout">
                            <LogOut size={16} />
                        </button>
                    </div>
                </div>
            </nav>
            <main className="app-main">
                <div className="container">
                    {health && !health.live && (
                        <div className="banner-fail mb-6" role="alert">
                            <AlertTriangle size={16} />
                            The API is not responding. The data below may be out of date.
                        </div>
                    )}
                    {activeTab === 'dashboard' && <DashboardView peers={peers} health={health} subnetStats={subnetStats} systemStats={systemStats} onRefresh={refresh} />}
                    {activeTab === 'peers' && <PeersView peers={peers} subnet={subnetStats?.subnet} {...peerActions} />}
                    {activeTab === 'observability' && <ObservabilityView health={health} peers={peers} systemStats={systemStats} />}
                    {activeTab === 'ddns' && <DDNSView />}
                    {activeTab === 'settings' && <SettingsView />}
                </div>
            </main>

            <footer style={{ borderTop: '1px solid var(--border-subtle)', padding: '16px', textAlign: 'center' }}>
                <span className="text-muted text-xs">
                    SamNet-WG v1.1.0
                </span>
            </footer>

            {modal?.type === 'create' && <CreatePeerModal onSaved={refresh} onClose={() => setModal(null)} />}
            {modal?.type === 'rename' && <RenamePeerModal peer={modal.peer} onSaved={refresh} onClose={() => setModal(null)} />}
            {modal?.type === 'options' && <OptionsModal peer={modal.peer} onSaved={refresh} onClose={() => setModal(null)} />}
            {modal?.type === 'limit' && <LimitModal peer={modal.peer} onSaved={refresh} onClose={() => setModal(null)} />}
        </div>
    )
}

function NavButton({ icon, active, onClick, title }) {
    return (
        <button
            onClick={onClick}
            className={`nav-link ${active ? 'active' : ''}`}
            title={title}
        >
            {icon}
        </button>
    )
}

function StatusIndicator({ label, status, pulse = true }) {
    const statusClass = status === 'ok' ? 'badge-ok' : status === 'warn' ? 'badge-warn' : 'badge-fail'
    const dotClass = status === 'ok' ? 'status-dot-ok' : status === 'warn' ? 'status-dot-warn' : 'status-dot-fail'
    return (
        <span className={`badge ${statusClass}`}>
            <span className={`status-dot ${dotClass} ${pulse ? 'status-dot-pulse' : ''}`}></span>
            {label}
        </span>
    )
}

const cpuText = (stats) => stats ? `${(stats.cpu_percent || 0).toFixed(1)}%` : '--'
const ramText = (stats) => stats ? `${stats.ram_used_mb || 0}MB / ${Math.round((stats.ram_total_mb || 0) / 1024)}GB` : '--'

// health.wireguard is null while the API cannot tell
const wireguardStatus = (health) => health?.wireguard == null ? 'warn' : health.wireguard ? 'ok' : 'fail'
const wireguardText = (health) => health?.wireguard == null ? 'UNKNOWN' : health.wireguard ? 'ONLINE' : 'DOWN'

function DashboardView({ peers, health, subnetStats, systemStats, onRefresh }) {
    const activePeers = peers.filter(p => !p.disabled).length
    const healthy = health?.live && health?.ready
    const handshakes = recentHandshakes(peers, 5)
    const talkers = peers.filter(p => peerUsage(p) > 0).sort((a, b) => peerUsage(b) - peerUsage(a)).slice(0, 5)

    return (
        <div className="animate-fade-in">
            <div className="panel panel-accent-cyan mb-6">
                <div className="panel-body flex flex-wrap gap-4 items-center justify-between">
                    <div className="flex items-center gap-4">
                        <div className={`status-dot ${!health ? 'status-dot-warn' : healthy ? 'status-dot-ok' : 'status-dot-fail'} status-dot-pulse`} style={{ width: 10, height: 10 }}></div>
                        <div>
                            <div className="text-sm font-semibold">SYSTEM STATUS</div>
                            <div className="text-xs text-muted">
                                {!health ? 'Checking...' : healthy ? 'API and database are working' : health.live ? 'The API cannot reach its database' : 'The API is not responding'}
                            </div>
                        </div>
                    </div>
                    {/* System Resources Mini-view */}
                    <div className="flex flex-wrap gap-4 text-xs text-muted">
                        <div className="flex items-center gap-2">
                            <Activity size={12} />
                            <span>CPU: <span className="text-primary font-mono">{cpuText(systemStats)}</span></span>
                        </div>
                        <div className="flex items-center gap-2">
                            <Server size={12} />
                            <span>RAM: <span className="text-primary font-mono">{ramText(systemStats)}</span></span>
                        </div>
                        {systemStats?.cpu_temp_c > 0 && (
                            <div className="flex items-center gap-2">
                                <Zap size={12} />
                                <span>TEMP: <span className="text-primary font-mono">{systemStats.cpu_temp_c.toFixed(1)}°C</span></span>
                            </div>
                        )}
                    </div>
                </div>
            </div>

            <div className="grid grid-cols-4 mb-6">
                <StatCard icon={<Users size={16} />} label="Active Peers" value={activePeers} />
                <StatCard icon={<Pause size={16} />} label="Disabled Peers" value={peers.length - activePeers} accent="amber" />
                <StatCard icon={<Network size={16} />} label="Subnet Capacity" value={subnetStats ? `${subnetStats.used} / ${subnetStats.total_capacity}` : '--'} />
                <StatCard icon={<Wifi size={16} />} label="WireGuard" value={wireguardText(health)} isStatus statusType={wireguardStatus(health)} />
            </div>


            <div className="grid grid-cols-2">
                <div className="panel">
                    <div className="panel-header">
                        <span className="panel-title">
                            <Clock size={14} />
                            RECENT HANDSHAKES
                        </span>
                        <button onClick={onRefresh} className="btn btn-ghost btn-sm" title="Refresh">
                            <RefreshCw size={12} />
                        </button>
                    </div>
                    <div className="panel-body">
                        {handshakes.length === 0 ? (
                            <div className="text-muted text-center py-6">No peer has connected yet</div>
                        ) : (
                            <div className="timeline">
                                {handshakes.map(peer => (
                                    <div key={peer.id} className="timeline-item">
                                        <div className="timeline-content">
                                            <div className="text-sm break-word">{peer.name}</div>
                                            <div className="timeline-time">{peer.allowed_ips}</div>
                                        </div>
                                        <div className="timeline-time">{peer.last_handshake}</div>
                                    </div>
                                ))}
                            </div>
                        )}
                    </div>
                </div>

                <div className="panel">
                    <div className="panel-header">
                        <span className="panel-title">
                            <TrendingUp size={14} />
                            TOP TALKERS
                        </span>
                    </div>
                    <div className="panel-body">
                        {talkers.length === 0 ? (
                            <div className="text-muted text-center py-6">No traffic data</div>
                        ) : talkers.map((peer, i) => (
                            <div key={peer.id} className="flex items-center justify-between gap-2 py-2" style={{ borderBottom: '1px solid var(--border-subtle)' }}>
                                <div className="flex items-center gap-2">
                                    <span className="text-xs font-bold text-accent" style={{ width: 16 }}>#{i + 1}</span>
                                    <span className="text-sm break-word">{peer.name}</span>
                                </div>
                                <span className="text-xs font-mono text-muted nowrap" title="Received from / sent to this peer">
                                    ↓{formatBytes(peer.rx_bytes)} ↑{formatBytes(peer.tx_bytes)}
                                </span>
                            </div>
                        ))}
                    </div>
                </div>
            </div>
        </div>
    )
}

function StatCard({ icon, label, value, accent, isStatus, statusType }) {
    const accentColor = accent === 'amber' ? 'var(--accent-amber)' : 'var(--accent-cyan)'
    return (
        <div className="stat-card">
            <div className="stat-label" style={{ color: accentColor }}>
                {icon}
                {label}
            </div>
            {isStatus ? (
                <StatusIndicator label={value} status={statusType} />
            ) : (
                <div className="stat-value">{value}</div>
            )}
        </div>
    )
}

function HealthItem({ label, status, detail }) {
    return (
        <div className="flex items-center justify-between py-2" style={{ borderBottom: '1px solid var(--border-subtle)' }}>
            <div className="flex items-center gap-3">
                <span className={`status-dot status-dot-${status}`}></span>
                <span className="text-sm">{label}</span>
            </div>
            <span className="text-xs font-mono text-muted">{detail}</span>
        </div>
    )
}

function PeerStatus({ peer }) {
    const label = !peer.disabled ? 'ACTIVE' : peer.disabled_reason === 'limit' ? 'LIMIT REACHED' : 'DISABLED'
    return <span className="nowrap"><StatusIndicator label={label} status={peer.disabled ? 'fail' : 'ok'} pulse={false} /></span>
}

function PeerLimit({ peer }) {
    if (!(peer.data_limit_gb > 0)) return <span className="text-[10px] text-muted">No Limit</span>
    const pct = limitPercent(peer)
    const level = pct >= 100 ? 'fail' : pct >= 90 ? 'warn' : 'ok'
    return (
        <div className="limit-cell">
            <div className="flex justify-between items-center text-[10px]">
                <span className="font-mono text-muted">{formatBytes(peer.data_limit_gb * 1024 ** 3)}{peer.limit_period === 'monthly' && '/month'}</span>
                <span className={level === 'ok' ? 'text-muted' : `text-${level}`}>{pct}%</span>
            </div>
            <div className="health-bar">
                <div className={`health-bar-fill health-bar-${level}`} style={{ width: `${pct}%` }}></div>
            </div>
        </div>
    )
}

function PeersView({ peers, subnet, onOpenCreate, onRefresh, onDelete, onDownload, onToggle, onRename, onOptions, onSetLimit, onResetUsage }) {
    const [query, setQuery] = useState('')
    const shown = filterPeers(peers, query)

    return (
        <div className="animate-fade-in">
            <div className="panel">
                <div className="panel-header flex-wrap">
                    <div className="flex flex-col">
                        <span className="panel-title">
                            <Users size={14} />
                            PEERS ({query.trim() ? `${shown.length} of ${peers.length}` : peers.length})
                        </span>
                        {subnet && (
                            <div className="mt-1">
                                <span className="badge badge-info text-[10px]">NETWORK: {subnet}</span>
                            </div>
                        )}
                    </div>
                    <div className="flex flex-wrap items-center gap-2">
                        <input
                            type="search"
                            className="input input-sm"
                            placeholder="Search name or IP"
                            aria-label="Search peers"
                            value={query}
                            onChange={e => setQuery(e.target.value)}
                        />
                        <button onClick={onRefresh} className="btn btn-ghost btn-sm">
                            <RefreshCw size={12} />
                            Refresh
                        </button>
                        <button onClick={onOpenCreate} className="btn btn-primary btn-sm">
                            <Plus size={12} />
                            New Peer
                        </button>
                    </div>
                </div>

                <div className="table-container">
                    <table className="table peers-table">
                        <thead>
                            <tr>
                                <th>Name</th>
                                <th>Address</th>
                                <th>Status</th>
                                <th>Last Handshake</th>
                                <th title="Received from the peer / sent to the peer">Received / Sent</th>
                                <th>Limit</th>
                                <th>Actions</th>
                            </tr>
                        </thead>
                        <tbody>
                            {shown.length === 0 ? (
                                <tr>
                                    <td colSpan="7" className="text-center py-6">
                                        {peers.length > 0 ? (
                                            <div className="text-muted">No peer matches "{query}"</div>
                                        ) : (
                                            <>
                                                <div className="text-muted mb-2">No peers configured</div>
                                                <button onClick={onOpenCreate} className="btn btn-primary btn-sm">Create First Peer</button>
                                            </>
                                        )}
                                    </td>
                                </tr>
                            ) : shown.map(peer => {
                                // The limit worker would switch it off again within seconds
                                const overLimit = peer.disabled && peer.disabled_reason === 'limit'
                                return (
                                    <tr key={peer.id}>
                                        <td className="cell-primary">
                                            {peer.name}
                                            {peer.expires_at > 0 && <div className="text-[10px] text-amber">{expiresIn(peer.expires_at)}</div>}
                                            {peer.client_routes && <div className="text-[10px] text-muted break-word" title="Traffic through the VPN">{routesText(peer.client_routes)}</div>}
                                        </td>
                                        <td className="cell-mono" data-label="Address">{peer.allowed_ips}</td>
                                        <td data-label="Status"><PeerStatus peer={peer} /></td>
                                        <td className="cell-mono text-muted" data-label="Last handshake">{peer.last_handshake || '--'}</td>
                                        <td className="cell-mono text-muted nowrap" data-label="Received / Sent">{formatBytes(peer.rx_bytes)} / {formatBytes(peer.tx_bytes)}</td>
                                        <td data-label="Limit"><PeerLimit peer={peer} /></td>
                                        <td>
                                            <div className="flex gap-1">
                                                <button onClick={() => onOptions(peer)} className="btn btn-ghost btn-sm" title="Expiry and Traffic">
                                                    <Settings size={12} />
                                                </button>
                                                <button onClick={() => onSetLimit(peer)} className="btn btn-ghost btn-sm" title="Set Data Limit">
                                                    <Gauge size={12} />
                                                </button>
                                                <button onClick={() => onResetUsage(peer)} className="btn btn-ghost btn-sm" title="Reset Usage">
                                                    <RotateCcw size={12} />
                                                </button>
                                                <button
                                                    onClick={() => onToggle(peer)}
                                                    disabled={overLimit}
                                                    className={`btn btn-ghost btn-sm ${peer.disabled ? 'text-ok' : 'text-warn'}`}
                                                    title={overLimit ? 'Raise the limit or reset the usage to enable' : peer.disabled ? 'Enable' : 'Disable'}
                                                >
                                                    {peer.disabled ? <Play size={12} /> : <Pause size={12} />}
                                                </button>
                                                <button onClick={() => onRename(peer)} className="btn btn-ghost btn-sm" title="Rename">
                                                    <Edit2 size={12} />
                                                </button>
                                                <a href={`/api/v1/peers/qr?id=${peer.id}`} target="_blank" rel="noreferrer" className="btn btn-ghost btn-sm" title="QR Code">
                                                    <Eye size={12} />
                                                </a>
                                                <button onClick={() => onDownload(peer)} className="btn btn-ghost btn-sm" title="Download Config">
                                                    <Download size={12} />
                                                </button>
                                                <button onClick={() => onDelete(peer)} className="btn btn-ghost btn-sm text-fail" title="Delete">
                                                    <Trash2 size={12} />
                                                </button>
                                            </div>
                                        </td>
                                    </tr>
                                )
                            })}
                        </tbody>
                    </table>
                </div>
            </div>
        </div>
    )
}

function ObservabilityView({ health, peers, systemStats }) {
    const totalRx = peers.reduce((sum, p) => sum + (p.rx_bytes || 0), 0)
    const totalTx = peers.reduce((sum, p) => sum + (p.tx_bytes || 0), 0)
    const share = (part) => totalRx + totalTx > 0 ? `${part / (totalRx + totalTx) * 100}%` : '0%'
    const activePeers = peers.filter(p => !p.disabled).length
    const disabledPeers = peers.filter(p => p.disabled).length

    // Format uptime
    const formatUptime = (seconds) => {
        if (!seconds) return '--'
        const days = Math.floor(seconds / 86400)
        const hours = Math.floor((seconds % 86400) / 3600)
        const mins = Math.floor((seconds % 3600) / 60)
        if (days > 0) return `${days}d ${hours}h`
        if (hours > 0) return `${hours}h ${mins}m`
        return `${mins}m`
    }

    // Alerts logic
    const alerts = []
    if (systemStats?.cpu_percent > 80) alerts.push({ type: 'warn', msg: 'High CPU usage' })
    if (systemStats?.ram_percent > 85) alerts.push({ type: 'warn', msg: 'High RAM usage' })
    if (systemStats?.cpu_temp_c > 70) alerts.push({ type: 'warn', msg: 'High CPU temperature' })
    if (systemStats?.disk_percent > 90) alerts.push({ type: 'fail', msg: 'Low disk space' })
    if (health && !health.live) alerts.push({ type: 'fail', msg: 'API not responding' })
    if (health?.live && !health.ready) alerts.push({ type: 'fail', msg: 'API not ready (database)' })
    if (health?.wireguard === false) alerts.push({ type: 'fail', msg: 'WireGuard interface wg0 is down' })

    return (
        <div className="animate-fade-in">
            {/* Top Stats Row */}
            <div className="grid grid-cols-4 mb-6">
                <div className="stat-card">
                    <div className="stat-label"><Users size={14} /> Total Peers</div>
                    <div className="stat-value-sm font-mono">{peers.length}</div>
                </div>
                <div className="stat-card">
                    <div className="stat-label"><CheckCircle size={14} /> Active</div>
                    <div className="stat-value-sm font-mono" style={{ color: 'var(--status-ok)' }}>{activePeers}</div>
                </div>
                <div className="stat-card">
                    <div className="stat-label"><Pause size={14} /> Disabled</div>
                    <div className="stat-value-sm font-mono" style={{ color: 'var(--accent-amber)' }}>{disabledPeers}</div>
                </div>
                <div className="stat-card">
                    <div className="stat-label"><Server size={14} /> Uptime</div>
                    <div className="stat-value-sm font-mono">{formatUptime(systemStats?.uptime_seconds)}</div>
                </div>
            </div>

            {/* Second Row: Health & Traffic */}
            <div className="grid grid-cols-2 mb-6">
                <div className="panel">
                    <div className="panel-header">
                        <span className="panel-title"><CheckCircle size={14} /> HEALTH</span>
                    </div>
                    <div className="panel-body">
                        <HealthItem label="API" status={!health ? 'warn' : health.live ? 'ok' : 'fail'} detail={!health ? 'checking' : health.live ? 'responding' : 'no answer'} />
                        <HealthItem label="Database" status={!health?.live ? 'warn' : health.ready ? 'ok' : 'fail'} detail={!health?.live ? 'unknown' : health.ready ? 'ready' : 'not ready'} />
                        <HealthItem label="WireGuard (wg0)" status={wireguardStatus(health)} detail={wireguardText(health).toLowerCase()} />
                    </div>
                </div>

                <div className="panel">
                    <div className="panel-header">
                        <span className="panel-title"><BarChart3 size={14} /> TRAFFIC SUMMARY</span>
                    </div>
                    <div className="panel-body">
                        <div className="flex justify-between mb-2">
                            <span className="text-muted text-xs">Sent to peers</span>
                            <span className="font-mono text-xs text-accent">{formatBytes(totalTx)}</span>
                        </div>
                        <div className="health-bar mb-3">
                            <div className="health-bar-fill health-bar-ok" style={{ width: share(totalTx) }}></div>
                        </div>
                        <div className="flex justify-between mb-2">
                            <span className="text-muted text-xs">Received from peers</span>
                            <span className="font-mono text-xs" style={{ color: 'var(--accent-amber)' }}>{formatBytes(totalRx)}</span>
                        </div>
                        <div className="health-bar">
                            <div className="health-bar-fill health-bar-warn" style={{ width: share(totalRx) }}></div>
                        </div>
                    </div>
                </div>
            </div>

            {/* Third Row: System & Alerts */}
            <div className="grid grid-cols-2">
                <div className="panel">
                    <div className="panel-header">
                        <span className="panel-title"><Activity size={14} /> SYSTEM RESOURCES</span>
                    </div>
                    <div className="panel-body">
                        <HealthItem label="CPU" status={!systemStats || systemStats.cpu_percent > 80 ? 'warn' : 'ok'} detail={cpuText(systemStats)} />
                        <HealthItem label="RAM" status={!systemStats || systemStats.ram_percent > 85 ? 'warn' : 'ok'} detail={ramText(systemStats)} />
                        <HealthItem label="Disk" status={!systemStats ? 'warn' : systemStats.disk_percent > 90 ? 'fail' : 'ok'} detail={systemStats ? `${(systemStats.disk_percent || 0).toFixed(1)}%` : '--'} />
                        {systemStats?.cpu_temp_c > 0 && (
                            <HealthItem label="Temp" status={systemStats.cpu_temp_c > 70 ? 'warn' : 'ok'} detail={`${systemStats.cpu_temp_c.toFixed(1)}°C`} />
                        )}
                    </div>
                </div>

                <div className="panel">
                    <div className="panel-header">
                        <span className="panel-title"><AlertTriangle size={14} /> ALERTS</span>
                    </div>
                    <div className="panel-body">
                        {alerts.length === 0 ? (
                            <div className="text-center py-4">
                                <CheckCircle size={24} className="text-ok mx-auto mb-2" />
                                <div className="text-sm text-muted">All systems nominal</div>
                            </div>
                        ) : (
                            alerts.map((alert, i) => (
                                <div key={i} className={`flex items-center gap-2 py-2 ${i < alerts.length - 1 ? 'border-b border-subtle' : ''}`}>
                                    <span className={`status-dot status-dot-${alert.type}`}></span>
                                    <span className="text-sm">{alert.msg}</span>
                                </div>
                            ))
                        )}
                    </div>
                </div>
            </div>
        </div>
    )
}

function DDNSView() {
    const [saved, setSaved] = useState(null)
    const [status, setStatus] = useState(null)
    const [form, setForm] = useState(null)
    const [busy, setBusy] = useState(false)
    const [message, setMessage] = useState(null)

    const load = useCallback(async () => {
        try {
            const [config, state] = await Promise.all([getJSON('/ddns/config'), getJSON('/ddns/status')])
            setSaved(config)
            setStatus(state)
            setForm({
                enabled: !!config.enabled,
                provider: config.provider || '',
                domain: config.domain || '',
                webhook_url: config.webhook_url || '',
                token: ''
            })
        } catch (err) {
            setMessage({ ok: false, text: err.message })
        }
    }, [])

    useEffect(() => { load() }, [load])

    // The result of a save arrives later: the API updates the record in the background
    const refreshStatus = useCallback(() => getJSON('/ddns/status').then(setStatus).catch(() => { }), [])
    usePolling(refreshStatus, 10000, true)

    const update = (key, value) => setForm(f => ({ ...f, [key]: value }))

    const run = async (path, body, done, reload) => {
        setBusy(true)
        setMessage(null)
        try {
            await api(path, { method: 'POST', body })
            await reload()
            setMessage({ ok: true, text: done })
        } catch (err) {
            await refreshStatus()
            setMessage({ ok: false, text: err.message })
        }
        setBusy(false)
    }

    const isWebhook = form?.provider === 'webhook'
    // A saved token belongs to its provider
    const tokenSaved = saved?.has_token && saved.provider === form?.provider

    const handleSave = () => {
        if (form.enabled && !form.provider) return setMessage({ ok: false, text: 'Select a provider first.' })
        if (form.enabled && !isWebhook && !form.domain.trim()) return setMessage({ ok: false, text: 'Enter the domain to update.' })
        if (form.enabled && !isWebhook && !form.token.trim() && !tokenSaved) return setMessage({ ok: false, text: 'Enter the API token of your DDNS provider.' })
        if (form.enabled && isWebhook && !/^https?:\/\//.test(form.webhook_url.trim())) return setMessage({ ok: false, text: 'Enter a webhook URL that starts with http:// or https://.' })
        run('/ddns/config', { ...form, domain: form.domain.trim(), webhook_url: form.webhook_url.trim() }, 'DDNS configuration saved.', load)
    }

    if (!form) {
        return (
            <div className="animate-fade-in text-center py-12">
                <div className={message ? 'text-fail' : 'text-muted'}>{message ? message.text : 'Loading DDNS configuration...'}</div>
                {message && <button onClick={() => { setMessage(null); load() }} className="btn btn-secondary btn-sm mt-4">Try Again</button>}
            </div>
        )
    }

    return (
        <div className="animate-fade-in">
            <div className="panel panel-accent-cyan mb-6">
                <div className="panel-header">
                    <span className="panel-title"><Globe size={14} /> DDNS STATUS</span>
                    <StatusIndicator label={!saved.enabled ? 'DISABLED' : status.last_error ? 'FAILING' : 'ENABLED'} status={!saved.enabled ? 'warn' : status.last_error ? 'fail' : 'ok'} />
                </div>
                <div className="panel-body">
                    {saved.provider ? (
                        <div className="grid grid-cols-2" style={{ gap: '24px' }}>
                            <div>
                                <div className="text-xs text-muted uppercase mb-1">Provider</div>
                                <div className="font-mono">{saved.provider}</div>
                            </div>
                            <div>
                                <div className="text-xs text-muted uppercase mb-1">Domain</div>
                                <div className="font-mono text-accent break-word">{saved.domain || '--'}</div>
                            </div>
                            <div>
                                <div className="text-xs text-muted uppercase mb-1">Last Update</div>
                                <div className="font-mono text-muted">{formatTime(status.last_update)}</div>
                            </div>
                            <div>
                                <div className="text-xs text-muted uppercase mb-1">Failed Attempts</div>
                                <div className="font-mono">{status.consecutive_fails || 0}</div>
                            </div>
                            {saved.enabled && status.last_error && (
                                <div className="col-span-2 text-sm text-fail break-word">{status.last_error}</div>
                            )}
                        </div>
                    ) : (
                        <div className="text-muted text-center py-4">
                            DDNS is not set up. Configure it below to keep a domain pointed at this server.
                        </div>
                    )}
                </div>
            </div>

            <div className="panel mb-6">
                <div className="panel-header">
                    <span className="panel-title"><Settings size={14} /> DDNS CONFIGURATION</span>
                </div>
                <div className="panel-body">
                    <div className="grid grid-cols-2" style={{ gap: '16px' }}>
                        <div>
                            <label className="input-label" htmlFor="ddns-provider">Provider</label>
                            <select id="ddns-provider" className="input" value={form.provider} onChange={e => update('provider', e.target.value)}>
                                <option value="">Select Provider...</option>
                                <option value="duckdns">DuckDNS</option>
                                <option value="cloudflare">Cloudflare</option>
                                <option value="webhook">Custom Webhook</option>
                            </select>
                        </div>
                        <div>
                            <label className="input-label" htmlFor="ddns-domain">Domain{isWebhook && ' (optional)'}</label>
                            <input
                                id="ddns-domain"
                                className="input"
                                placeholder={form.provider === 'duckdns' ? 'e.g. myhome.duckdns.org' : 'e.g. vpn.example.com'}
                                value={form.domain}
                                onChange={e => update('domain', e.target.value)}
                            />
                        </div>
                        {isWebhook && (
                            <div className="col-span-2">
                                <label className="input-label" htmlFor="ddns-webhook">Webhook URL</label>
                                <input
                                    id="ddns-webhook"
                                    className="input"
                                    placeholder="https://example.com/update-ip"
                                    value={form.webhook_url}
                                    onChange={e => update('webhook_url', e.target.value)}
                                />
                            </div>
                        )}
                        <div className="col-span-2">
                            <label className="input-label" htmlFor="ddns-token">API Token / Key</label>
                            <input
                                id="ddns-token"
                                type="password"
                                className="input"
                                autoComplete="off"
                                placeholder={tokenSaved ? 'Saved (leave blank to keep it)' : 'Enter API token'}
                                value={form.token}
                                onChange={e => update('token', e.target.value)}
                            />
                        </div>
                        <div className="flex items-center gap-3">
                            <input
                                type="checkbox"
                                id="ddns-enabled"
                                checked={form.enabled}
                                onChange={e => update('enabled', e.target.checked)}
                            />
                            <label htmlFor="ddns-enabled" className="text-sm">Enable DDNS Auto-Update</label>
                        </div>
                    </div>
                    {message && <div className={`mt-4 ${message.ok ? 'text-ok text-sm' : 'form-error'}`} role="status">{message.text}</div>}
                    <div className="flex flex-wrap gap-3 mt-6">
                        <button onClick={handleSave} disabled={busy} className="btn btn-primary">Save Configuration</button>
                        <button
                            onClick={() => run('/ddns/force-update', undefined, 'DDNS record updated.', refreshStatus)}
                            disabled={busy || !saved.enabled}
                            title={saved.enabled ? undefined : 'Enable and save DDNS first'}
                            className="btn btn-secondary"
                        >
                            Force Update Now
                        </button>
                    </div>
                </div>
            </div>
        </div>
    )
}

function SettingsView() {
    const [passwordSaved, setPasswordSaved] = useState(false)
    const [backup, setBackup] = useState({ busy: false, error: '' })

    const handleBackup = async () => {
        setBackup({ busy: true, error: '' })
        try {
            await download('/backup?download=true', 'samnet-backup.tar.gz')
            setBackup({ busy: false, error: '' })
        } catch (err) {
            setBackup({ busy: false, error: err.message })
        }
    }

    return (
        <div className="animate-fade-in">
            <div className="grid grid-cols-2 mb-6">
                <div className="panel">
                    <div className="panel-header">
                        <span className="panel-title"><Lock size={14} /> ACCOUNT</span>
                    </div>
                    <div className="panel-body">
                        <PasswordForm onDone={() => setPasswordSaved(true)} />
                        {passwordSaved && (
                            <div className="text-sm text-ok mt-4" role="status">Password changed. Other devices were logged out.</div>
                        )}
                    </div>
                </div>
            </div>

            <div className="panel">
                <div className="panel-header">
                    <span className="panel-title"><Download size={14} /> BACKUP</span>
                </div>
                <div className="panel-body">
                    <div className="flex flex-wrap gap-4 items-center justify-between">
                        <div>
                            <div className="text-sm mb-1">Download Full Backup</div>
                            <div className="text-xs text-muted">
                                Includes the database, keys, WireGuard config and client configs. Keep the file private.
                                To restore it, run <span className="font-mono">samnet</span> on the server.
                            </div>
                        </div>
                        <button onClick={handleBackup} disabled={backup.busy} className="btn btn-primary btn-sm">
                            <Download size={12} />
                            {backup.busy ? 'Preparing...' : 'Download Backup'}
                        </button>
                    </div>
                    {backup.error && <div className="form-error mt-4" role="alert">{backup.error}</div>}
                </div>
            </div>
        </div>
    )
}

export default App
