"""Local JSON-lines bridge between TV Deck and the pyatv client."""
import asyncio
from copy import deepcopy
import ipaddress
import json
import os
from pathlib import Path
import sys

import pyatv
from pyatv.const import InputAction, Protocol
from pyatv.exceptions import BlockedStateError, NotSupportedError, ProtocolError
from pyatv.storage.file_storage import FileStorage


REMOTE_KEYS = frozenset({
    "up", "down", "left", "right", "select", "menu", "home",
    "play_pause", "skip_backward", "skip_forward", "volume_up", "volume_down",
})


class Remote:
    def __init__(self, path):
        self.loop = asyncio.get_running_loop()
        self.storage = FileStorage(str(path), self.loop)
        self.devices = {}
        self.pairing = None
        self.pairing_id = None
        self.pairing_protocol = None
        self.media_tv = None
        self.tv = None
        self.connected_id = None

    async def cancel_pairing(self):
        pairing, self.pairing = self.pairing, None
        self.pairing_id = None
        self.pairing_protocol = None
        if pairing:
            await pairing.close()

    async def disconnect(self):
        tv, self.tv = self.tv, None
        self.connected_id = None
        media_tv, self.media_tv = self.media_tv, None
        tasks = [task for device in (tv, media_tv) if device for task in device.close()]
        if tasks:
            await asyncio.gather(*tasks, return_exceptions=True)

    async def scan(self, host):
        hosts = [str(ipaddress.IPv4Address(host))] if host else None
        devices = await pyatv.scan(
            self.loop, timeout=4, protocol={Protocol.Companion, Protocol.AirPlay},
            hosts=hosts, storage=self.storage,
        )
        self.devices = {
            device.identifier: device
            for device in devices
            if (service := device.get_service(Protocol.Companion))
            and service.enabled and device.identifier
        }
        return {"devices": [
            {
                "id": key, "name": tv.name, "address": str(tv.address),
                "paired": bool(tv.get_service(Protocol.Companion).credentials),
            }
            for key, tv in sorted(self.devices.items(), key=lambda item: item[1].name.casefold())
        ]}

    async def start_pairing(self, device_id, protocol):
        await self.cancel_pairing()
        device = self.devices[device_id]
        self.pairing = await pyatv.pair(
            device, protocol, self.loop, storage=self.storage, name="TV Deck",
        )
        self.pairing_id = device_id
        self.pairing_protocol = protocol
        try:
            await self.pairing.begin()
        except BaseException:
            await self.cancel_pairing()
            raise
        return {"needsPIN": True}

    async def connect_protocol(self, device, protocol):
        config = deepcopy(device)
        for service in config.services:
            if service.protocol != protocol:
                service.enabled = False
        return await pyatv.connect(config, self.loop, protocol=protocol, storage=self.storage)

    async def connect(self, device_id, force_pair=False):
        await self.cancel_pairing()
        await self.disconnect()
        device = self.devices[device_id]
        if force_pair or not device.get_service(Protocol.Companion).credentials:
            return await self.start_pairing(device_id, Protocol.Companion)
        for attempt in range(2):
            try:
                self.tv = await self.connect_protocol(device, Protocol.Companion)
                self.connected_id = device_id
                break
            except ProtocolError as error:
                if attempt or str(error) != "Command _systemInfo failed":
                    raise
                await asyncio.sleep(0.75)
        return {}

    async def finish_pairing(self, pin):
        if self.pairing is None:
            raise ValueError("Start pairing again from the device menu.")
        device_id = self.pairing_id
        protocol = self.pairing_protocol
        try:
            self.pairing.pin(int(pin))
            await self.pairing.finish()
            if not self.pairing.has_paired:
                raise ValueError("Pairing failed. Check the code on your TV.")
            self.devices[device_id].apply(await self.storage.get_settings(self.devices[device_id]))
            await self.storage.save()
        finally:
            await self.cancel_pairing()
        if protocol == Protocol.AirPlay:
            return {}
        try:
            return await self.connect(device_id)
        except Exception as error:
            raise RuntimeError(
                f"Pairing saved. Couldn’t connect to the Apple TV: {error}. "
                "Select it from Devices to reconnect."
            ) from error

    async def now_playing(self):
        device = self.devices.get(self.connected_id)
        service = device.get_service(Protocol.AirPlay) if device else None
        if service is None or not service.enabled:
            return {"mediaUnavailable": "AirPlay metadata is unavailable for this Apple TV."}
        if not service.credentials:
            return {"mediaNeedsPairing": True}
        if self.media_tv is None:
            self.media_tv = await self.connect_protocol(device, Protocol.AirPlay)
        try:
            playing = await self.media_tv.metadata.playing()
            try:
                app = self.media_tv.metadata.app
            except NotSupportedError:
                app = None
        except NotSupportedError:
            return {"mediaUnavailable": "This Apple TV did not expose playback details."}
        except Exception:
            media_tv, self.media_tv = self.media_tv, None
            await asyncio.gather(*media_tv.close(), return_exceptions=True)
            raise
        state = playing.device_state.name
        # Swiptv can report Paused while video is running and pin elapsed time at zero.
        if app and (app.name or "").casefold() == "swiptv" and state == "Paused":
            state = "Playback status unavailable"
        return {"nowPlaying": {
            "app": (app.name or app.identifier) if app else None,
            "title": playing.title,
            "detail": playing.series_name or playing.artist or playing.album,
            "state": state,
        }}

    async def handle(self, request):
        operation = request["operation"]
        value = request.get("value", "")
        if operation == "scan":
            return await self.scan(value)
        if operation == "connect" or operation == "pair":
            return await self.connect(value, force_pair=operation == "pair")
        if operation == "pin":
            return await self.finish_pairing(value)
        if operation == "cancel":
            await self.cancel_pairing()
            return {}
        if self.tv is None:
            raise ValueError("Connect to your Apple TV first.")

        if operation == "media_pair":
            if self.connected_id not in self.devices:
                raise ValueError("Search for the Apple TV again before pairing AirPlay.")
            return await self.start_pairing(self.connected_id, Protocol.AirPlay)
        if operation == "now_playing":
            return await self.now_playing()

        if operation in REMOTE_KEYS:
            await getattr(self.tv.remote_control, operation)()
        elif operation == "wake":
            await self.tv.power.turn_on()
        elif operation == "sleep":
            await self.tv.power.turn_off()
        elif operation in ("control_center", "audio_output"):
            controls = self.tv.remote_control
            await controls.home(InputAction.Hold)
            if operation == "audio_output":
                # Wait for the panel to take focus before navigating its tiles.
                await asyncio.sleep(0.55)
                await controls.down()
                await asyncio.sleep(0.15)
                await controls.down()
                await asyncio.sleep(0.15)
                await controls.select()
        elif operation == "text":
            if await self.tv.keyboard.text_get() is None:
                raise ValueError("Open a text field on the Apple TV first.")
            await self.tv.keyboard.text_append(value)
        elif operation == "keyboard_text":
            await self.tv.keyboard.text_append(value)
        elif operation == "keyboard_space":
            if await self.tv.keyboard.text_get() is None:
                await self.tv.remote_control.play_pause()
            else:
                await self.tv.keyboard.text_append(" ")
        elif operation == "keyboard_delete":
            current = await self.tv.keyboard.text_get()
            if current:
                await self.tv.keyboard.text_set(current[:-1])
        elif operation == "apps":
            return {"apps": [
                {"id": app.identifier, "name": app.name}
                for app in sorted(await self.tv.apps.app_list(), key=lambda app: app.name.casefold())
            ]}
        elif operation == "launch":
            await self.tv.apps.launch_app(value)
        else:
            raise ValueError("Unknown remote command.")
        return {}

    async def dispatch(self, request):
        try:
            return await self.handle(request)
        except BlockedStateError:
            device_id = self.connected_id
            if device_id is None or device_id not in self.devices:
                raise RuntimeError("The Apple TV disconnected. Select it from Devices to reconnect.")
            result = await self.connect(device_id)
            if result.get("needsPIN"):
                await self.cancel_pairing()
                raise RuntimeError("The Apple TV disconnected. Select it from Devices to pair again.")
            return await self.handle(request)


async def main():
    os.umask(0o077)
    path = Path(sys.argv[1])
    path.parent.mkdir(parents=True, exist_ok=True)
    remote = Remote(path)
    await remote.storage.load()

    try:
        while line := await asyncio.to_thread(sys.stdin.readline):
            request = json.loads(line)
            try:
                response = await asyncio.wait_for(remote.dispatch(request), timeout=20)
            except TimeoutError:
                response = {"error": "The Apple TV did not respond. Check its network connection."}
            except Exception as error:
                response = {"error": str(error).strip() or type(error).__name__}
            print(json.dumps({"id": request["id"], **response}), flush=True)
    finally:
        try:
            await remote.cancel_pairing()
        finally:
            await remote.disconnect()


if __name__ == "__main__":
    asyncio.run(main())
