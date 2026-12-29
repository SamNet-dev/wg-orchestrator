import React, { useState } from 'react'
import { api } from './api'
import { NAME_RULE, isValidPeerName, parseLimit, routesMode, dateToEpoch, epochToDate } from './lib'

// onSubmit throws an Error to show its message in the form; otherwise the dialog closes.
function FormModal({ title, submitLabel, onSubmit, onClose, children }) {
    const [error, setError] = useState('')
    const [busy, setBusy] = useState(false)

    const handleSubmit = async (e) => {
        e.preventDefault()
        setBusy(true)
        setError('')
        try {
            await onSubmit()
            onClose()
        } catch (err) {
            setError(err.message)
            setBusy(false)
        }
    }

    return (
        <div className="modal-overlay" onClick={onClose}>
            <div className="modal" role="dialog" aria-label={title} onClick={e => e.stopPropagation()}>
                <div className="modal-header">
                    <h3 className="modal-title">{title}</h3>
                </div>
                <form onSubmit={handleSubmit}>
                    <div className="modal-body">
                        {children}
                        {error && <div className="form-error mt-4" role="alert">{error}</div>}
                    </div>
                    <div className="modal-footer">
                        <button type="button" onClick={onClose} className="btn btn-ghost">Cancel</button>
                        <button type="submit" disabled={busy} className="btn btn-primary">{busy ? 'Saving...' : submitLabel}</button>
                    </div>
                </form>
            </div>
        </div>
    )
}

const LIMIT_RULE = 'Enter a whole number of GB without a unit, for example 50. Use 0 for no limit.'

function LimitFields({ text, setText, period, setPeriod, autoFocus }) {
    return (
        <div className="grid grid-cols-2" style={{ gap: '12px' }}>
            <div>
                <label className="input-label" htmlFor="peer-limit">Data limit in GB (0 = none)</label>
                <input id="peer-limit" autoFocus={autoFocus} inputMode="numeric" className="input" value={text} onChange={e => setText(e.target.value)} />
            </div>
            <div>
                <label className="input-label" htmlFor="peer-period">Counts</label>
                <select id="peer-period" className="input" value={period} onChange={e => setPeriod(e.target.value)}>
                    <option value="total">In total</option>
                    <option value="monthly">Per month</option>
                </select>
            </div>
        </div>
    )
}

function RoutesFields({ mode, setMode, custom, setCustom }) {
    return (
        <>
            <label className="input-label" htmlFor="peer-routes">Traffic through the VPN</label>
            <select id="peer-routes" className="input" value={mode} onChange={e => setMode(e.target.value)}>
                <option value="all">All traffic</option>
                <option value="vpn">Only the VPN network</option>
                <option value="custom">Selected networks</option>
            </select>
            {mode === 'custom' && (
                <input
                    className="input mt-2"
                    aria-label="Networks"
                    placeholder="e.g. vpn, 192.168.1.0/24"
                    value={custom}
                    onChange={e => setCustom(e.target.value)}
                />
            )}
        </>
    )
}

function routesValue(mode, custom) {
    if (mode !== 'custom') return mode === 'vpn' ? 'vpn' : ''
    if (!custom.trim()) throw new Error('Enter at least one network, for example 192.168.1.0/24.')
    return custom.trim()
}

export function CreatePeerModal({ onSaved, onClose }) {
    const [name, setName] = useState('')
    const [isTemporary, setIsTemporary] = useState(false)
    const [expiryDays, setExpiryDays] = useState(7)
    const [limitText, setLimitText] = useState('0')
    const [period, setPeriod] = useState('total')
    const [mode, setMode] = useState('all')
    const [custom, setCustom] = useState('')

    const save = async () => {
        const peerName = name.trim()
        if (!isValidPeerName(peerName)) throw new Error(NAME_RULE)
        const limit = parseLimit(limitText)
        if (limit === null) throw new Error(LIMIT_RULE)
        const body = { name: peerName, data_limit_gb: limit, limit_period: period, client_routes: routesValue(mode, custom) }
        if (isTemporary) body.expires_in = expiryDays
        await api('/peers', { method: 'POST', body })
        onSaved()
    }

    return (
        <FormModal title="Add New Peer" submitLabel="Create Peer" onSubmit={save} onClose={onClose}>
            <label className="input-label" htmlFor="peer-name">Device Name</label>
            <input
                id="peer-name"
                autoFocus
                className="input"
                placeholder="e.g. macbook-pro"
                value={name}
                onChange={e => setName(e.target.value)}
            />

            <div className="mt-4 flex items-center gap-2">
                <input
                    type="checkbox"
                    id="tempPeer"
                    checked={isTemporary}
                    onChange={e => setIsTemporary(e.target.checked)}
                />
                <label htmlFor="tempPeer" className="text-sm">Temporary Access (deleted when it expires)</label>
            </div>

            {isTemporary && (
                <div className="mt-4">
                    <label className="input-label" htmlFor="peer-expiry">Expires in (days)</label>
                    <select
                        id="peer-expiry"
                        className="input"
                        value={expiryDays}
                        onChange={e => setExpiryDays(parseInt(e.target.value, 10))}
                    >
                        <option value="1">1 day</option>
                        <option value="3">3 days</option>
                        <option value="7">7 days</option>
                        <option value="14">14 days</option>
                        <option value="30">30 days</option>
                        <option value="90">90 days</option>
                        <option value="365">1 year</option>
                    </select>
                </div>
            )}

            <div className="mt-4"><LimitFields text={limitText} setText={setLimitText} period={period} setPeriod={setPeriod} /></div>
            <div className="mt-4"><RoutesFields mode={mode} setMode={setMode} custom={custom} setCustom={setCustom} /></div>
        </FormModal>
    )
}

export function RenamePeerModal({ peer, onSaved, onClose }) {
    const [name, setName] = useState(peer.name)

    const save = async () => {
        const newName = name.trim()
        if (newName === peer.name) return
        if (!isValidPeerName(newName)) throw new Error(NAME_RULE)
        await api(`/peers/${peer.id}`, { method: 'PUT', body: { name: newName } })
        onSaved()
    }

    return (
        <FormModal title={`Rename ${peer.name}`} submitLabel="Rename" onSubmit={save} onClose={onClose}>
            <label className="input-label" htmlFor="rename-peer">New Name</label>
            <input id="rename-peer" autoFocus className="input" value={name} onChange={e => setName(e.target.value)} />
        </FormModal>
    )
}

export function LimitModal({ peer, onSaved, onClose }) {
    const [text, setText] = useState(String(peer.data_limit_gb || 0))
    const [period, setPeriod] = useState(peer.limit_period || 'total')

    const save = async () => {
        const limit = parseLimit(text)
        if (limit === null) throw new Error(LIMIT_RULE)
        await api(`/peers/${peer.id}`, { method: 'PUT', body: { data_limit_gb: limit, limit_period: period } })
        onSaved()
    }

    return (
        <FormModal title={`Data limit for ${peer.name}`} submitLabel="Save Limit" onSubmit={save} onClose={onClose}>
            <LimitFields text={text} setText={setText} period={period} setPeriod={setPeriod} autoFocus />
            <p className="text-xs text-muted mt-2">
                Counts data in both directions. The peer is disabled when it reaches the limit.
                {period === 'monthly' && ' It starts again from 0 on the 1st of each month (UTC).'}
            </p>
        </FormModal>
    )
}

export function OptionsModal({ peer, onSaved, onClose }) {
    const startMode = routesMode(peer.client_routes)
    const [expires, setExpires] = useState(peer.expires_at > 0)
    const [date, setDate] = useState(epochToDate(peer.expires_at || Date.now() / 1000 + 7 * 86400))
    const [mode, setMode] = useState(startMode)
    const [custom, setCustom] = useState(startMode === 'custom' ? peer.client_routes.replaceAll(',', ', ') : '')

    const save = async () => {
        const body = {}
        const routes = routesValue(mode, custom)
        if (routes !== (peer.client_routes || '')) body.client_routes = routes
        if (!expires && peer.expires_at) body.expires_at = 0
        // An unchanged day keeps its exact time
        if (expires && !(peer.expires_at && date === epochToDate(peer.expires_at))) {
            body.expires_at = dateToEpoch(date)
            if (!(body.expires_at > Date.now() / 1000)) throw new Error('Choose today or a later day.')
        }
        if (Object.keys(body).length === 0) return
        await api(`/peers/${peer.id}`, { method: 'PUT', body })
        onSaved()
    }

    return (
        <FormModal title={`Settings for ${peer.name}`} submitLabel="Save" onSubmit={save} onClose={onClose}>
            <div className="flex items-center gap-2">
                <input type="checkbox" id="peer-expires" checked={expires} onChange={e => setExpires(e.target.checked)} />
                <label htmlFor="peer-expires" className="text-sm">Delete this peer after a date</label>
            </div>
            {expires && (
                <input
                    type="date"
                    className="input mt-2"
                    aria-label="Last day"
                    min={epochToDate(Date.now() / 1000)}
                    value={date}
                    onChange={e => setDate(e.target.value)}
                />
            )}
            <div className="mt-4"><RoutesFields mode={mode} setMode={setMode} custom={custom} setCustom={setCustom} /></div>
            <p className="text-xs text-muted mt-2">A change here needs the new config on the device: scan the QR code or download it again.</p>
        </FormModal>
    )
}
