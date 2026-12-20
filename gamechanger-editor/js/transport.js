/*
 * Talks to the instrument through Chrome's WebUSB, or WebHID if the
 * instrument turns out to present itself as a HID device (UNVERIFIED which).
 * Every request waits for its response (request | 0x80) before the next.
 */
(function (root) {
  'use strict';
  var P = root.GCProtocol;
  var TIMEOUT_MS = 1500;

  function GCTransport(onLog, onDisconnect) {
    this.onLog = onLog || function () {};
    this.onDisconnect = onDisconnect || function () {};
    this.kind = null;      // 'usb' | 'hid'
    this.device = null;
    this.pending = null;   // {expect, resolve, reject, timer}
    this.queue = Promise.resolve();
    this.epIn = null;
    this.epOut = null;
    this.ifaceNum = 0;
    this.reading = false;
  }

  GCTransport.supported = function () {
    return { usb: !!(navigator && navigator.usb), hid: !!(navigator && navigator.hid) };
  };

  GCTransport.prototype.connect = async function (mode) {
    var sup = GCTransport.supported();
    if (!sup.usb && !sup.hid) throw new Error('This browser cannot talk to USB devices. Open this page in Google Chrome or Microsoft Edge.');
    if (mode !== 'hid' && sup.usb) {
      try {
        await this._connectUsb();
        return this.kind;
      } catch (e) {
        if (e && e.name === 'NotFoundError') throw new Error('No instrument was chosen.');
        this.onLog('note', 'WebUSB did not work (' + e.message + '). Trying HID mode…');
        if (mode === 'usb' || !sup.hid) throw e;
      }
    }
    await this._connectHid();
    return this.kind;
  };

  GCTransport.prototype._connectUsb = async function () {
    var dev = await navigator.usb.requestDevice({ filters: [{ vendorId: P.USB_VENDOR_ID }] });
    await dev.open();
    if (dev.configuration === null) await dev.selectConfiguration(1);
    var iface = dev.configuration.interfaces[0];
    await dev.claimInterface(iface.interfaceNumber);
    var alt = iface.alternate;
    var epIn = null, epOut = null;
    alt.endpoints.forEach(function (ep) {
      if (ep.direction === 'in' && !epIn) epIn = ep;
      if (ep.direction === 'out' && !epOut) epOut = ep;
    });
    if (!epIn || !epOut) throw new Error('The instrument did not offer the expected USB endpoints.');
    this.device = dev;
    this.kind = 'usb';
    this.ifaceNum = iface.interfaceNumber;
    this.epIn = epIn;
    this.epOut = epOut;
    this.onLog('note', 'Connected over WebUSB (interface ' + iface.interfaceNumber + ', class ' + alt.interfaceClass +
      ', in ep ' + epIn.endpointNumber + ' ' + epIn.type + ', out ep ' + epOut.endpointNumber + ' ' + epOut.type + ')');
    this._usbReadLoop();
    var self = this;
    this._usbDisconnect = function (ev) { if (ev.device === self.device) self._dropped(); };
    navigator.usb.addEventListener('disconnect', this._usbDisconnect);
  };

  GCTransport.prototype._usbReadLoop = async function () {
    this.reading = true;
    while (this.reading && this.device) {
      try {
        var r = await this.device.transferIn(this.epIn.endpointNumber, P.REPORT_SIZE);
        if (r.data && r.data.byteLength) this._received(new Uint8Array(r.data.buffer, r.data.byteOffset, r.data.byteLength));
      } catch (e) {
        if (this.reading) this.onLog('error', 'USB read failed: ' + e.message);
        break;
      }
    }
  };

  GCTransport.prototype._connectHid = async function () {
    var devs = await navigator.hid.requestDevice({ filters: [{ vendorId: P.USB_VENDOR_ID }] });
    if (!devs.length) throw new Error('No instrument was chosen.');
    var dev = devs[0];
    if (!dev.opened) await dev.open();
    var self = this;
    dev.addEventListener('inputreport', function (ev) {
      self._received(new Uint8Array(ev.data.buffer, ev.data.byteOffset, ev.data.byteLength));
    });
    this._hidDisconnect = function (ev) { if (ev.device === self.device) self._dropped(); };
    navigator.hid.addEventListener('disconnect', this._hidDisconnect);
    this.device = dev;
    this.kind = 'hid';
    this.onLog('note', 'Connected in HID mode (' + (dev.productName || 'unnamed device') + ')');
  };

  GCTransport.prototype._dropped = function () {
    this.reading = false;
    this.device = null;
    if (this.pending) { clearTimeout(this.pending.timer); this.pending.reject(new Error('The instrument was unplugged.')); this.pending = null; }
    this.onDisconnect();
  };

  GCTransport.prototype.disconnect = async function () {
    var dev = this.device;
    this.reading = false;
    this.device = null;
    if (!dev) return;
    try {
      if (this.kind === 'usb') { await dev.releaseInterface(this.ifaceNum); await dev.close(); }
      else await dev.close();
    } catch (e) { /* already gone */ }
    if (this._usbDisconnect) navigator.usb.removeEventListener('disconnect', this._usbDisconnect);
    if (this._hidDisconnect) navigator.hid.removeEventListener('disconnect', this._hidDisconnect);
  };

  GCTransport.prototype._received = function (bytes) {
    this.onLog('in', P.toHex(bytes.slice(0, 24)) + (bytes.length > 24 ? '…' : ''));
    var p = this.pending;
    if (!p) return;
    if (bytes[0] === p.expect) {
      clearTimeout(p.timer);
      this.pending = null;
      p.resolve(bytes.slice(1));
    } else {
      this.onLog('note', 'Ignored an unexpected reply 0x' + bytes[0].toString(16) + ' (waiting for 0x' + p.expect.toString(16) + ')');
    }
  };

  GCTransport.prototype._send = async function (buf) {
    this.onLog('out', P.toHex(buf.slice(0, 24)) + '…');
    if (this.kind === 'usb') await this.device.transferOut(this.epOut.endpointNumber, buf);
    else await this.device.sendReport(0, buf); // UNVERIFIED: assumes no HID report IDs
  };

  /** Send one command and resolve with the response payload (bytes after the command byte). */
  GCTransport.prototype.request = function (cmd, payload) {
    var self = this;
    var run = function () {
      if (!self.device) return Promise.reject(new Error('No instrument connected.'));
      return new Promise(function (resolve, reject) {
        var expect = cmd | 0x80;
        self.pending = {
          expect: expect, resolve: resolve, reject: reject,
          timer: setTimeout(function () {
            if (self.pending && self.pending.expect === expect) {
              self.pending = null;
              reject(new Error('The instrument did not answer command 0x' + cmd.toString(16) + '.'));
            }
          }, TIMEOUT_MS)
        };
        self._send(P.buildRequest(cmd, payload)).catch(function (e) {
          clearTimeout(self.pending && self.pending.timer);
          self.pending = null;
          reject(e);
        });
      });
    };
    var result = this.queue.then(run, run);
    this.queue = result.catch(function () {});
    return result;
  };

  root.GCTransport = GCTransport;
})(window);
