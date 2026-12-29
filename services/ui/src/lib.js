// Pure helpers, covered by lib.test.js

const UNITS = ['B', 'KB', 'MB', 'GB', 'TB', 'PB']

export function formatBytes(bytes) {
    if (!(bytes > 0)) return '0 B'
    const i = Math.min(UNITS.length - 1, Math.floor(Math.log(bytes) / Math.log(1024)))
    return `${parseFloat((bytes / 1024 ** i).toFixed(1))} ${UNITS[i]}`
}

export const peerUsage = (peer) => (peer.rx_bytes || 0) + (peer.tx_bytes || 0)

export function limitPercent(peer) {
    if (!(peer.data_limit_gb > 0)) return 0
    return Math.min(100, Math.floor((peerUsage(peer) / (peer.data_limit_gb * 1024 ** 3)) * 100))
}

// Whole GB only: "0.5" or "500MB" must be refused, not silently turned into another limit.
export function parseLimit(text) {
    return /^\d{1,6}$/.test(text.trim()) ? parseInt(text, 10) : null
}

// What the device sends through the VPN: '' = everything, else networks and/or the word vpn
export const routesMode = (routes) => !routes ? 'all' : routes === 'vpn' ? 'vpn' : 'custom'
export const routesText = (routes) => ({ all: 'All traffic', vpn: 'VPN only' }[routesMode(routes)] || routes.replaceAll(',', ', '))

// <input type="date"> works in local time; the peer keeps working until the end of that day.
export function dateToEpoch(date) {
    const m = /^(\d{4})-(\d{2})-(\d{2})$/.exec(date)
    return m ? Math.floor(new Date(+m[1], +m[2] - 1, +m[3], 23, 59, 59).getTime() / 1000) : null
}

export function epochToDate(epochSeconds) {
    const d = new Date(epochSeconds * 1000)
    return [d.getFullYear(), d.getMonth() + 1, d.getDate()].map(n => String(n).padStart(2, '0')).join('-')
}

export const NAME_RULE = 'Use 1 to 32 letters, digits, - or _. Start with a letter or digit.'
export const isValidPeerName = (name) => /^[A-Za-z0-9][A-Za-z0-9_-]{0,31}$/.test(name)

export function filterPeers(peers, query) {
    const q = query.trim().toLowerCase()
    if (!q) return peers
    return peers.filter(p => p.name.toLowerCase().includes(q) || (p.allowed_ips || '').includes(q))
}

// The API sends handshakes as "12s ago", "5m ago", "3h ago", "2d ago". Returns seconds, or null for never.
export function handshakeAge(text) {
    const m = /^(\d+)([smhd]) ago$/.exec(text || '')
    return m ? parseInt(m[1], 10) * { s: 1, m: 60, h: 3600, d: 86400 }[m[2]] : null
}

export function recentHandshakes(peers, count) {
    return peers
        .map(peer => ({ peer, age: handshakeAge(peer.last_handshake) }))
        .filter(x => x.age !== null)
        .sort((a, b) => a.age - b.age)
        .slice(0, count)
        .map(x => x.peer)
}

export function expiresIn(epochSeconds, nowMs = Date.now()) {
    if (!epochSeconds) return ''
    const left = epochSeconds - nowMs / 1000
    if (left <= 0) return 'expired'
    if (left < 3600) return `expires in ${Math.ceil(left / 60)}m`
    if (left < 86400) return `expires in ${Math.ceil(left / 3600)}h`
    return `expires in ${Math.ceil(left / 86400)}d`
}

// Go sends 0001-01-01 for "no time yet"
export function formatTime(iso) {
    if (!iso || iso.startsWith('0001-')) return 'Never'
    return new Date(iso).toLocaleString()
}

// One readable sentence from an error response: JSON {"error"}, plain text, or a proxy's HTML page.
export function errorMessage(status, text) {
    try {
        const { error } = JSON.parse(text)
        if (error) return String(error)
    } catch { /* not JSON */ }
    if (status === 0 || (status >= 502 && status <= 504)) return 'The server is not reachable. Check that the API is running.'
    const plain = (text || '').trim()
    if (plain && !plain.startsWith('<')) return plain.slice(0, 200)
    return `Request failed (${status})`
}
