import React, { useState } from 'react'
import { Shield, Users, Lock, AlertTriangle } from 'lucide-react'
import { PasswordForm } from './PasswordForm'

function LoginShell({ subtitle, children }) {
    return (
        <div className="login-container">
            <div className="login-logo text-accent">
                <pre className="login-ascii" aria-hidden="true" style={{ opacity: 0.15 }}>{`
   ███████╗ ██████╗ ███╗   ███╗███╗   ██╗███████╗████████╗
   ██╔════╝██╔══██╗████╗ ████║████╗  ██║██╔════╝╚══██╔══╝
   ███████╗███████║██╔████╔██║██╔██╗ ██║█████╗     ██║   
   ╚════██║██╔══██║██║╚██╔╝██║██║╚██╗██║██╔══╝     ██║   
   ███████║██║  ██║██║ ╚═╝ ██║██║ ╚████║███████╗   ██║   
   ╚══════╝╚═╝  ╚═╝╚═╝     ╚═╝╚═╝  ╚═══╝╚══════╝   ╚═╝   
                    `}</pre>
            </div>

            <div className="login-box animate-scale-in glass shimmer">
                <div className="flex flex-col items-center gap-3 mb-8">
                    <Shield size={48} className="text-accent-cyan" fill="currentColor" fillOpacity={0.15} />
                    <div className="text-center">
                        <h1 className="text-3xl font-extrabold tracking-tighter text-white">
                            SAMNET<span className="text-accent-cyan">WG</span>
                        </h1>
                        <p className="text-[10px] text-muted font-mono tracking-[0.3em] uppercase mt-1">{subtitle}</p>
                    </div>
                </div>
                {children}
            </div>
        </div>
    )
}

const iconClass = 'absolute left-3 top-3 text-muted pointer-events-none group-focus-within:text-accent-cyan transition-colors'
const labelClass = 'input-label group-focus-within:text-accent-cyan transition-colors'

export function Login({ onLogin, error }) {
    const [username, setUsername] = useState('')
    const [password, setPassword] = useState('')
    const [busy, setBusy] = useState(false)

    const handleSubmit = async (e) => {
        e.preventDefault()
        setBusy(true)
        await onLogin(username, password)
        setBusy(false)
    }

    return (
        <LoginShell subtitle="Access Control">
            <form onSubmit={handleSubmit} className="w-full">
                <div className="space-y-5">
                    <div className="group">
                        <label className={labelClass} htmlFor="login-user">Username</label>
                        <div className="relative">
                            <input
                                id="login-user"
                                className="input pl-10"
                                value={username}
                                onChange={e => setUsername(e.target.value)}
                                autoComplete="username"
                                autoCapitalize="none"
                                autoFocus
                                required
                            />
                            <Users size={16} className={iconClass} />
                        </div>
                    </div>
                    <div className="group">
                        <label className={labelClass} htmlFor="login-pass">Password</label>
                        <div className="relative">
                            <input
                                id="login-pass"
                                type="password"
                                className="input pl-10"
                                value={password}
                                onChange={e => setPassword(e.target.value)}
                                autoComplete="current-password"
                                required
                            />
                            <Lock size={16} className={iconClass} />
                        </div>
                    </div>
                </div>

                {error && (
                    <div role="alert" className="mt-5 p-3 bg-status-fail-dim border border-status-fail/30 rounded-md flex items-center gap-3 text-status-fail text-xs font-semibold animate-shake">
                        <AlertTriangle size={16} fill="currentColor" fillOpacity={0.2} style={{ flexShrink: 0 }} />
                        <span className="flex-1">{error}</span>
                    </div>
                )}

                <button type="submit" disabled={busy} className="btn btn-primary w-full mt-8 py-3 font-bold tracking-wide">
                    <Lock size={14} />
                    {busy ? 'LOGGING IN...' : 'LOG IN'}
                </button>
            </form>
        </LoginShell>
    )
}

export function ForcedPasswordChange({ onDone, onLogout }) {
    return (
        <LoginShell subtitle="Set a new password">
            <p className="text-sm text-secondary mb-6">
                This account still uses the default password. Choose your own password to continue.
            </p>
            <PasswordForm onDone={onDone} submitLabel="Save and Continue" />
            <button type="button" onClick={onLogout} className="btn btn-ghost btn-sm mt-4">Log out</button>
        </LoginShell>
    )
}

export function Connecting({ offline }) {
    return (
        <div className="bg-base flex h-screen items-center justify-center p-6">
            <div className="flex flex-col items-center gap-4 text-center">
                <Shield size={48} className="text-accent-cyan animate-pulse" />
                <div className="text-xs font-mono text-accent-cyan tracking-widest">
                    {offline ? 'THE API IS NOT REACHABLE. RETRYING...' : 'CONNECTING...'}
                </div>
                {offline && <div className="text-sm text-muted">On the server, check that the samnet-wg-api container is running.</div>}
            </div>
        </div>
    )
}
