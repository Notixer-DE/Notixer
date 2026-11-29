<script setup>
import { nextTick, onMounted, onUnmounted, ref } from 'vue';
import QRCode from 'qrcode';

const props = defineProps({
  account: { type: String, required: true },
  existingVault: { type: Boolean, default: false },
});
const emit = defineEmits(['close', 'expired']);
const server = ref(window.location.origin);
const recoveryKey = ref('');
const error = ref('');
const busy = ref(false);
const qr = ref('');
const modal = ref(null);
const remaining = ref(0);
const request = new AbortController();
let expiry;
let opener;

function focusable() {
  return [...modal.value.querySelectorAll('input:not(:disabled), button:not(:disabled)')];
}

function handleKey(event) {
  if (event.key === 'Escape') {
    event.preventDefault();
    emit('close');
    return;
  }
  if (event.key !== 'Tab') return;
  const items = focusable();
  const index = items.indexOf(document.activeElement);
  if (index < 0 || (event.shiftKey ? index === 0 : index === items.length - 1)) {
    event.preventDefault();
    (event.shiftKey ? items.at(-1) : items[0])?.focus();
  }
}

onMounted(() => {
  opener = document.activeElement;
  document.addEventListener('keydown', handleKey);
  focusable()[0]?.focus();
});

onUnmounted(() => {
  document.removeEventListener('keydown', handleKey);
  request.abort();
  clearInterval(expiry);
  recoveryKey.value = '';
  qr.value = '';
  if (opener?.isConnected) opener.focus();
});

function serverOrigin(value) {
  const hint = 'Enter the HTTPS origin of your sync server, without a path.';
  let url;
  try {
    url = new URL(value.trim());
  } catch {
    throw new Error(hint);
  }
  const loopback = ['localhost', '127.0.0.1', '[::1]'].includes(url.hostname);
  if ((url.protocol !== 'https:' && !(loopback && url.protocol === 'http:')) ||
      url.username || url.password || url.pathname !== '/' || url.search || url.hash) {
    throw new Error(hint);
  }
  return url.origin;
}

async function generate() {
  if (busy.value) return;
  busy.value = true;
  error.value = '';
  qr.value = '';
  clearInterval(expiry);
  try {
    const origin = serverOrigin(server.value);
    const key = props.existingVault ? recoveryKey.value.trim() : '';
    if (key && !/^[A-Za-z0-9_-]{43}=?$/.test(key)) {
      throw new Error('Enter a valid Notixer recovery key.');
    }
    const response = await fetch(`/admin/api/accounts/${props.account}/pairing`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: '{}',
      signal: request.signal,
    });
    if (response.status === 401) {
      emit('expired');
      return;
    }
    if (!response.ok) throw new Error('Could not create a pairing code. Reload the account and try again.');
    const invitation = await response.json();
    const deadline = Date.now() + invitation.expires_in * 1000;
    const payload = {
      v: 1, server: origin, account: invitation.account,
      code: invitation.code, needsKey: invitation.needs_key, ...(key && { key }),
    };
    const image = await QRCode.toDataURL('notixer-pair:' + JSON.stringify(payload), {
      errorCorrectionLevel: 'M', width: 420,
    });
    if (request.signal.aborted) return;
    qr.value = image;
    remaining.value = Math.max(0, Math.ceil((deadline - Date.now()) / 1000));
    expiry = setInterval(() => {
      remaining.value = Math.max(0, Math.ceil((deadline - Date.now()) / 1000));
      if (remaining.value === 0) {
        clearInterval(expiry);
        qr.value = '';
        error.value = 'This pairing code has expired. Generate a new code to continue.';
        nextTick(() => modal.value && focusable()[0]?.focus());
      }
    }, 250);
    nextTick(() => modal.value && focusable()[0]?.focus());
  } catch (cause) {
    if (!request.signal.aborted) {
      error.value = cause instanceof Error && !(cause instanceof TypeError)
        ? cause.message : 'Could not generate the QR code. Check the server address and connection.';
    }
  } finally {
    recoveryKey.value = '';
    busy.value = false;
  }
}
</script>

<template>
  <div class="modal-backdrop">
    <section ref="modal" class="modal" role="dialog" aria-modal="true" aria-labelledby="pair-device-title">
      <h2 class="modal-title" id="pair-device-title">Pair a device</h2>
      <p class="modal-subtitle">In Notixer, open Sync settings and choose Scan pairing QR code.</p>
      <p v-if="error" class="error-msg" role="alert">{{ error }}</p>
      <template v-if="qr">
        <img class="pairing-qr" :src="qr" alt="One-time Notixer device pairing QR code">
        <p class="modal-subtitle">This code can pair one device. Keep it private.</p>
        <p class="modal-subtitle" role="timer">Expires in {{ Math.floor(remaining / 60) }}:{{ String(remaining % 60).padStart(2, '0') }}</p>
        <button class="btn btn-primary" @click="emit('close')">Done</button>
      </template>
      <form v-else @submit.prevent="generate">
        <div class="form-group">
          <label class="form-label" for="pair-server">Sync server address</label>
          <input id="pair-server" v-model="server" type="url" class="form-control" required :disabled="busy">
        </div>
        <div v-if="existingVault" class="form-group">
          <label class="form-label" for="pair-key">Recovery key (optional)</label>
          <input id="pair-key" v-model="recoveryKey" type="password" class="form-control"
            autocomplete="off" spellcheck="false" :disabled="busy" aria-describedby="pair-key-help">
          <p class="modal-subtitle" id="pair-key-help">
            For an existing vault, paste its recovery key to include it in the QR code.
            The dashboard uses it only on this device. You can also enter it in Notixer after scanning.
          </p>
        </div>
        <div class="pairing-actions">
          <button class="btn btn-outline" type="button" @click="emit('close')">Cancel</button>
          <button class="btn btn-primary" type="submit" :disabled="busy">{{ busy ? 'Generating…' : 'Generate QR code' }}</button>
        </div>
      </form>
    </section>
  </div>
</template>
