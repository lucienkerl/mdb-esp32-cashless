import { describe, expect, it } from 'vitest'
import { isOtaProblem, otaUpdateState } from '../otaUpdates'

const NOW = Date.parse('2026-12-27T20:00:00Z')
const minAgo = (m: number) => new Date(NOW - m * 60_000).toISOString()

describe('otaUpdateState', () => {
  it('waits for the device, then says it did not answer', () => {
    expect(otaUpdateState({ status: 'triggered', created_at: minAgo(2) }, NOW)).toBe('inProgress')
    expect(otaUpdateState({ status: 'triggered', created_at: minAgo(16) }, NOW)).toBe('noResponse')
  })

  it('keeps a reported result whatever its age', () => {
    expect(otaUpdateState({ status: 'installed', created_at: minAgo(9999) }, NOW)).toBe('installed')
    expect(otaUpdateState({ status: 'failed', created_at: minAgo(1) }, NOW)).toBe('failed')
    expect(otaUpdateState({ status: 'unknown', created_at: minAgo(9999) }, NOW)).toBe('unknown')
    expect(otaUpdateState({ status: 'rolled_back', created_at: minAgo(9999) }, NOW)).toBe('rolledBack')
  })

  it('flags only failures as a problem', () => {
    expect((['inProgress', 'noResponse', 'installed', 'failed', 'rolledBack', 'unknown'] as const).filter(isOtaProblem))
      .toEqual(['failed', 'rolledBack'])
  })
})
