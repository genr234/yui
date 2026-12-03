<script lang="ts">
  /**
   * Reads a session ticket with the kiosk's camera: the QR code on a
   * player's phone (their ticket page) or on a Wallet pass. Finds the saved
   * session it belongs to and hands it to `onFound`; the Welcome back screen
   * then seats everyone. The camera is on only while this is open, and no
   * frame leaves the kiosk. Styles: apps.css.
   */
  import { onDestroy, onMount } from "svelte";
  import jsQR from "jsqr";
  import XIcon from "lucide-svelte/icons/x";
  import ScanIcon from "lucide-svelte/icons/scan-qr-code";
  import { lookupTicket, ticketToken, type SavedSession } from "../../sdk/sessions";

  export let onFound: (session: SavedSession) => void;
  export let onClose: () => void;

  type State = "starting" | "scanning" | "looking" | "no-camera";
  let state: State = "starting";
  let notice = "";
  let video: HTMLVideoElement | undefined;
  let stream: MediaStream | null = null;
  let timer: number | undefined;
  let closed = false;
  // The last code read, so one held-up ticket is not looked up over and over.
  let lastText = "";
  let lastAt = 0;

  const canvas = document.createElement("canvas");
  const context = canvas.getContext("2d", { willReadFrequently: true });

  function stop() {
    window.clearInterval(timer);
    timer = undefined;
    for (const track of stream?.getTracks() ?? []) track.stop();
    stream = null;
  }

  function messageFor(error: unknown) {
    const text = error instanceof Error ? error.message : String(error);
    if (text.startsWith("other_account")) return "That ticket is from another Yui account's kiosk.";
    if (text.startsWith("not_found")) return "That ticket has expired or its session was forgotten.";
    if (text.startsWith("not_connected")) return "Connect this kiosk to an account to use tickets.";
    return "Couldn't read that ticket. Try again.";
  }

  async function found(token: string) {
    state = "looking";
    try {
      const session = await lookupTicket(token);
      if (closed) return;
      stop();
      onFound(session);
    } catch (error) {
      if (closed) return;
      notice = messageFor(error);
      state = "scanning";
    }
  }

  function scan() {
    if (state !== "scanning" || !video || video.readyState < 2 || !context) return;
    const width = 640;
    const height = Math.round((video.videoHeight / video.videoWidth) * width) || 480;
    if (canvas.width !== width || canvas.height !== height) {
      canvas.width = width;
      canvas.height = height;
    }
    context.drawImage(video, 0, 0, width, height);
    const code = jsQR(context.getImageData(0, 0, width, height).data, width, height, { inversionAttempts: "dontInvert" });
    if (!code?.data) return;
    const now = Date.now();
    if (code.data === lastText && now - lastAt < 4000) return;
    lastText = code.data;
    lastAt = now;
    const token = ticketToken(code.data);
    if (token) void found(token);
    else notice = "That's not a Yui ticket. Hold up the code from your ticket or Wallet pass.";
  }

  onMount(async () => {
    try {
      if (!navigator.mediaDevices?.getUserMedia) throw new Error("unsupported");
      stream = await navigator.mediaDevices.getUserMedia({ video: { facingMode: "user", width: { ideal: 1280 }, height: { ideal: 720 } }, audio: false });
      if (closed) return stop();
      if (video) {
        video.srcObject = stream;
        await video.play().catch(() => {});
      }
      state = "scanning";
      timer = window.setInterval(scan, 180);
    } catch {
      state = "no-camera";
    }
  });

  onDestroy(() => {
    closed = true;
    stop();
  });

  function close() {
    closed = true;
    stop();
    onClose();
  }
</script>

<div class="ticket-scan-scrim" role="presentation" on:click|self={close}>
  <section class="ticket-scan" role="dialog" aria-modal="true" aria-label="Scan a ticket">
    <header class="ticket-scan-head">
      <span class="ticket-scan-title"><ScanIcon size={22} strokeWidth={2.4} /> Scan a ticket</span>
      <button class="icon-button" type="button" aria-label="Close" on:click={close}><XIcon size={18} strokeWidth={2.4} /></button>
    </header>
    {#if state === "no-camera"}
      <div class="ticket-scan-empty">
        <strong>No camera here</strong>
        <p>This kiosk can't use a camera. Pick your session from the list instead.</p>
      </div>
    {:else}
      <div class="ticket-scan-view" class:looking={state === "looking"}>
        <!-- svelte-ignore a11y-media-has-caption -->
        <video bind:this={video} muted playsinline></video>
        <span class="ticket-scan-frame" aria-hidden="true"><i></i><i></i><i></i><i></i></span>
        {#if state === "starting"}<span class="ticket-scan-hint">Starting the camera…</span>{/if}
        {#if state === "looking"}<span class="ticket-scan-hint">Found it. Finding your session…</span>{/if}
      </div>
      <p class="ticket-scan-help">Hold your ticket's QR code up to the camera: from your phone or your Wallet.</p>
      {#if notice}<p class="ticket-scan-notice" role="status">{notice}</p>{/if}
    {/if}
  </section>
</div>
