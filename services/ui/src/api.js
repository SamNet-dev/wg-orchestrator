import { errorMessage } from './lib'

export class ApiError extends Error {
    constructor(status, text) {
        super(errorMessage(status, text))
        this.status = status
    }
    get offline() { return this.status === 0 || (this.status >= 502 && this.status <= 504) }
    get passwordChangeRequired() { return this.status === 403 && this.message === 'password_change_required' }
}

function getCSRFToken() {
    const match = document.cookie.match(/csrf_token=([^;]+)/)
    return match ? match[1] : ''
}

// App registers here to react to an ended session or a forced password change.
let onAuthError = () => { }
export const setAuthErrorHandler = (fn) => { onAuthError = fn }

export async function api(path, { method = 'GET', body } = {}) {
    const headers = {}
    if (method !== 'GET') headers['X-CSRF-Token'] = getCSRFToken()
    if (body !== undefined) headers['Content-Type'] = 'application/json'

    let res
    try {
        res = await fetch(`/api/v1${path}`, { method, headers, body: body === undefined ? undefined : JSON.stringify(body) })
    } catch {
        throw new ApiError(0, '')
    }
    if (!res.ok) {
        const err = new ApiError(res.status, await res.text().catch(() => ''))
        if (path !== '/login' && (err.status === 401 || err.passwordChangeRequired)) onAuthError(err)
        throw err
    }
    return res
}

export const getJSON = async (path) => (await api(path)).json()

// Fetched first, so that an error shows as a message and not as a page of JSON.
export async function download(path, fallbackName) {
    const res = await api(path)
    const name = /filename="?([^";]+)"?/.exec(res.headers.get('Content-Disposition') || '')?.[1] || fallbackName
    const url = URL.createObjectURL(await res.blob())
    const a = document.createElement('a')
    a.href = url
    a.download = name
    a.click()
    setTimeout(() => URL.revokeObjectURL(url), 10000)
}

// nginx answers unknown paths with the app's HTML and status 200, so the body has to be checked too.
async function probe(path) {
    try {
        const res = await fetch(path, { cache: 'no-store' })
        const text = await res.text()
        return { ok: res.ok && !text.trimStart().startsWith('<'), text }
    } catch {
        return { ok: false, text: '' }
    }
}

export async function getHealth() {
    const [live, ready] = await Promise.all([probe('/health/live'), probe('/health/ready')])
    return {
        live: live.ok,
        ready: ready.ok,
        // /health/ready stays 200 without wg0 and says so in its text; null = unknown
        wireguard: ready.ok ? !/inaccessible/i.test(ready.text) : null
    }
}
