import { expect, it } from 'vitest';
import { timeStickErrorMessage } from '../../src/features/timestick/errors';

it('shows the underlying recovery instruction without native wrapper or source location', () => {
  expect(timeStickErrorMessage(new Error('FunctionCallException: Calling ramFirmwareInfo failed (at ExpoModulesCore/AsyncFunction.swift:92)\n→ Caused by: UnexpectedException: Reconnect Time Stick before trying again. (at ExpoModulesCore/UnexpectedException.swift:13)')))
    .toBe('Reconnect Time Stick before trying again.');
});
it('preserves useful error details and plain JavaScript messages', () => {
  expect(timeStickErrorMessage(new Error('Device rejected command (status 5, firmware error 92).'))).toBe('Device rejected command (status 5, firmware error 92).');
  expect(timeStickErrorMessage('Loading cancelled.')).toBe('Loading cancelled.');
});
