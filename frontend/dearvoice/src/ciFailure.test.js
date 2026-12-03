import { describe, expect, it } from 'vitest'

// CI 실패 확인용 테스트입니다. 머지 금지 (#67)
describe('CI 실패 확인', () => {
  it('일부러 실패한다', () => {
    expect(1).toBe(2)
  })
})
