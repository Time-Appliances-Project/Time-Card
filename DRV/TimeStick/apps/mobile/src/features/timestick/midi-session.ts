import type { MIDITimingStatus } from './native';
import { midiDashboard } from './midi-data';

/** UI policy only. The native transport independently validates every command. */
export function midiSession(status: MIDITimingStatus | null) {
  const fresh = status?.connected === true && status.receiving &&
    Number.isFinite(status.controlAgeSeconds) && status.controlAgeSeconds! >= 0 && status.controlAgeSeconds! < 2;
  const control = status?.control;
  const grandmaster = status?.electedRole ? status.electedRole === 'grandmaster' : control?.profile === 'HardwareGM' && control.hardwareGrandmasterSupported === true;
  const dualRole = control?.dualRoleSupported === true && control.hardwareGrandmasterSupported === true &&
    control.supportedRoles?.length === 2 && control.supportedRoles.includes('follower') && control.supportedRoles.includes('grandmaster');
  const selectedRole = dualRole && (status?.selectedRole === 'automatic' && status.automaticRoleSupported || status?.selectedRole === 'grandmaster' || status?.selectedRole === 'follower') ? status.selectedRole : grandmaster ? 'grandmaster' : 'follower';
  // Stop retains the previous runtime profile in its acknowledgment. A dual-role
  // stick can start its selected PTP role after confirmed host-clock cleanup.
  const supportedProfile = control?.profile === 'PI' || control?.profile === 'AppServo' || grandmaster ||
    (control?.profile === 'HostClock' && dualRole);
  const acknowledged = fresh && status?.commandsSupported === true && control?.result === 0;
  const continuous = status?.continuousNegotiated === true && control?.continuousSupported === true && control.leaseSeconds === 15;
  const active = acknowledged && control.armed;
  const runningContinuously = active && continuous && status?.continuousRun === true;
  // A stopped device may still need an explicit Stop to acknowledge a
  // recoverable startup fault. Keep that control visible after ownership clears.
  const unsettled = status?.mayOwnActiveRun === true || !!status?.shutdownError || active || (fresh && !!control?.error);
  const ready = acknowledged && !unsettled && !control.armed && control.error === 0 &&
    control.nominalAndBuffersRestored && (status?.continuousNegotiated !== true || continuous) && supportedProfile && Number.isInteger(control.domain) && control.domain >= 0 && control.domain <= 255 && control.maximumDurationSeconds === 60;
  const canStop = status?.connected === true && status.commandPortAvailable === true &&
    ((status.receiving && status.commandsSupported) || status.mayOwnActiveRun === true);
  const measurementAge = status?.lastMeasurementAgeSeconds;
  const completedFollowerExchange = active && control?.phase === 2 &&
    // A peer can advertise an eight-second minimum Delay_Req interval. Do not
    // claim that its valid exchanges stopped between those scheduled samples.
    typeof measurementAge === 'number' && Number.isFinite(measurementAge) && measurementAge >= 0 && measurementAge < 12 &&
    midiDashboard(status).rows.some(row => row.generation === control.generation);
  const label = !status?.connected ? 'Connect your Time Stick' : !status.receiving ? 'Waiting for timing telemetry' :
    status.electedRole && status.mayOwnActiveRun && !control?.error ? (status.electedRole === 'grandmaster' ? 'Automatic: Grandmaster' : status.electedRole === 'follower' ? 'Automatic: Follower' : 'Automatic: Listening') :
    !fresh ? 'Checking device controls' : control?.error ? `Device error ${control.error}` :
    active ? (control.phase === 2 ? (grandmaster ? 'Hardware grandmaster running' : completedFollowerExchange ? 'PTP follower receiving exchanges' : 'PTP follower awaiting exchange') : (grandmaster ? 'Starting hardware grandmaster' : 'Starting PTP follower')) : ready ? (selectedRole === 'grandmaster' ? 'Ready for hardware grandmaster' : 'Ready for PTP') : 'Device status needs attention';
  const canSelectRole = ready && dualRole && !status?.commandBusy && status?.gnss?.mayOwnRX !== true;
  const stoppedMessage = ready && control?.phase === 9 && ([2, 4].includes(control.operation) || control.profile === 'AppServo' && control.operation === 7)
    ? 'PTP has stopped. The device confirmed clock correction and packet buffers restored. Check the Ethernet peer before starting again.' : null;
  const recoveryMessage = fresh && control?.error === 2
    ? 'The Ethernet link did not become ready at a speed supported by this firmware. Check the cable, powered peer and negotiated port speed, then choose Stop and wait for Ready. Firmware 74 and 75 require a 2.5 Gb/s link for timing; Switchberry front ports negotiate at up to 1 Gb/s. If Stop fails, unplug Time Stick from USB for 15 seconds and reload timing firmware.'
    : fresh && control?.error === 41
      ? grandmaster
        ? 'The Time Stick could not validate its local PTP clock while transmitting. Stop the run and collect device diagnostics if this repeats.'
        : 'The Time Stick could not validate its own Delay_Req transmit timestamp. This error does not mean a PTP reply timed out. Stop the run and collect device diagnostics if this repeats.'
    : fresh && control && [91, 92, 94, 99].includes(control.error)
      ? 'Hardware cleanup could not be confirmed. Unplug Time Stick from USB for 15 seconds, reconnect it, and load timing firmware before trying again.' : null;
  return { fresh, active, ready, canStop, unsettled, label, recoveryMessage, stoppedMessage, continuous, runningContinuously, completedFollowerExchange, grandmaster, dualRole, selectedRole, canSelectRole };
}
