import React, { useState } from 'react'
import { api } from './api'

export const MIN_PASSWORD = 8

export function PasswordForm({ onDone, submitLabel = 'Change Password' }) {
    const [form, setForm] = useState({ current: '', next: '', confirm: '' })
    const [saving, setSaving] = useState(false)
    const [error, setError] = useState('')

    const field = (key, label, autoComplete) => (
        <div className="mb-3">
            <label className="input-label" htmlFor={`pw-${key}`}>{label}</label>
            <input
                id={`pw-${key}`}
                type="password"
                className="input"
                autoComplete={autoComplete}
                value={form[key]}
                onChange={e => setForm(f => ({ ...f, [key]: e.target.value }))}
                required
            />
        </div>
    )

    const handleSubmit = async (e) => {
        e.preventDefault()
        if (form.next.length < MIN_PASSWORD) return setError(`The new password needs at least ${MIN_PASSWORD} characters.`)
        if (form.next !== form.confirm) return setError('The new passwords do not match.')
        if (form.next === form.current) return setError('The new password must be different from the current one.')
        setSaving(true)
        setError('')
        try {
            await api('/users/password', { method: 'POST', body: { current_password: form.current, new_password: form.next } })
            setForm({ current: '', next: '', confirm: '' })
            onDone()
        } catch (err) {
            setError(err.message)
        } finally {
            setSaving(false)
        }
    }

    return (
        <form onSubmit={handleSubmit}>
            {field('current', 'Current Password', 'current-password')}
            {field('next', 'New Password', 'new-password')}
            {field('confirm', 'Confirm New Password', 'new-password')}
            {error && <div className="form-error mb-3" role="alert">{error}</div>}
            <button type="submit" className="btn btn-primary btn-sm" disabled={saving}>
                {saving ? 'Saving...' : submitLabel}
            </button>
        </form>
    )
}
