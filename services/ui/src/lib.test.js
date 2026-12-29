import test from 'node:test'
import assert from 'node:assert/strict'
import {
    formatBytes, limitPercent, parseLimit, isValidPeerName, filterPeers,
    handshakeAge, recentHandshakes, expiresIn, formatTime, errorMessage,
    routesMode, routesText, dateToEpoch, epochToDate
} from './lib.js'

test('formatBytes covers empty values and TB', () => {
    assert.equal(formatBytes(0), '0 B')
    assert.equal(formatBytes(undefined), '0 B')
    assert.equal(formatBytes(1536), '1.5 KB')
    assert.equal(formatBytes(1.7e12), '1.5 TB')
    assert.equal(formatBytes(5e18), '4440.9 PB')
})

test('limitPercent', () => {
    assert.equal(limitPercent({ data_limit_gb: 0, rx_bytes: 5 }), 0)
    assert.equal(limitPercent({ data_limit_gb: 2, rx_bytes: 1024 ** 3, tx_bytes: 0 }), 50)
    assert.equal(limitPercent({ data_limit_gb: 1, rx_bytes: 1024 ** 3, tx_bytes: 9e9 }), 100)
})

test('parseLimit takes whole GB only', () => {
    assert.equal(parseLimit('0'), 0)
    assert.equal(parseLimit(' 50 '), 50)
    for (const bad of ['', '0.5', '500MB', '-1', '1e3', 'abc', '9999999']) assert.equal(parseLimit(bad), null, bad)
})

test('peer names', () => {
    for (const ok of ['a', 'mac-book_1', 'x'.repeat(32)]) assert.ok(isValidPeerName(ok), ok)
    for (const bad of ['', '-a', '_a', 'a b', "a'b", 'x'.repeat(33), 'a|b']) assert.ok(!isValidPeerName(bad), bad)
})

test('filterPeers matches name and address', () => {
    const peers = [{ name: 'Alice', allowed_ips: '10.0.0.2/32' }, { name: 'bob', allowed_ips: '10.0.0.30/32' }]
    assert.equal(filterPeers(peers, ' ').length, 2)
    assert.deepEqual(filterPeers(peers, 'ALI').map(p => p.name), ['Alice'])
    assert.deepEqual(filterPeers(peers, '0.30').map(p => p.name), ['bob'])
})

test('handshakes are sorted by age and never-connected peers are left out', () => {
    assert.equal(handshakeAge('2h ago'), 7200)
    assert.equal(handshakeAge('never'), null)
    assert.equal(handshakeAge(undefined), null)
    const peers = [{ name: 'a', last_handshake: '2d ago' }, { name: 'b' }, { name: 'c', last_handshake: '9s ago' }]
    assert.deepEqual(recentHandshakes(peers, 5).map(p => p.name), ['c', 'a'])
})

test('expiresIn', () => {
    assert.equal(expiresIn(null), '')
    assert.equal(expiresIn(1000, 2000 * 1000), 'expired')
    assert.equal(expiresIn(1000 + 90, 1000 * 1000), 'expires in 2m')
    assert.equal(expiresIn(1000 + 7200, 1000 * 1000), 'expires in 2h')
    assert.equal(expiresIn(1000 + 86400 * 6 + 5, 1000 * 1000), 'expires in 7d')
})

test('formatTime hides the Go zero time', () => {
    assert.equal(formatTime('0001-01-01T00:00:00Z'), 'Never')
    assert.equal(formatTime(''), 'Never')
    assert.match(formatTime('2026-05-01T10:00:00Z'), /2026/)
})

test('errorMessage', () => {
    assert.equal(errorMessage(409, '{"error":"Peer name already exists"}'), 'Peer name already exists')
    assert.equal(errorMessage(401, 'Invalid Credentials\n'), 'Invalid Credentials')
    assert.match(errorMessage(502, '<html>502 Bad Gateway</html>'), /not reachable/)
    assert.match(errorMessage(0, ''), /not reachable/)
    assert.equal(errorMessage(500, '<html></html>'), 'Request failed (500)')
})

test('routes', () => {
    assert.deepEqual([routesMode(''), routesMode(undefined), routesMode('vpn'), routesMode('vpn,10.0.0.0/8')], ['all', 'all', 'vpn', 'custom'])
    assert.equal(routesText(''), 'All traffic')
    assert.equal(routesText('vpn'), 'VPN only')
    assert.equal(routesText('vpn,10.0.0.0/8'), 'vpn, 10.0.0.0/8')
})

test('a date is the end of that local day, and comes back as the same date', () => {
    const at = dateToEpoch('2027-02-03')
    assert.equal(new Date(at * 1000).getHours(), 23)
    assert.equal(epochToDate(at), '2027-02-03')
    assert.equal(epochToDate(at + 1), '2027-02-04')
    assert.equal(dateToEpoch(''), null)
})
