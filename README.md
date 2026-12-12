# Ubuntu 24.04 Hyper-V Enhanced Session Setup

> **Archived:** no longer maintained. Written for Ubuntu 24.04 and not tested on 26.04 LTS. The fixes for a clean 24.04 install came from [Nothing9495](https://github.com/Nothing9495) in [#1](https://github.com/Arelius-D/ubuntu-24.04-hyperv-enhanced-session/pull/1); their [fork](https://github.com/Nothing9495/Ubuntu-24.04-Enhanced-Session-Setup-Script) is where any further work would be.

An automated, idempotent script to get Hyper-V Enhanced Session (XRDP) working on Ubuntu 24.04. 

## The Problem
Setting up Enhanced Session on Ubuntu 24.04 is currently broken out-of-the-box using older methods. Recent Ubuntu updates introduced a performance regression with the default Xorg backend over XRDP, leading to hours upon hours of troubleshooting because the methods out there just aren't covering everything. There is way too much guesswork and they are prone to several errors along the way. I took it upon myself to find a workable solution for the latest `Ubuntu Desktop 24.04.4 LTS` release.

## The Solution
This script automates the necessary workarounds. It abandons the broken Xorg backend entirely and forces the system to use TigerVNC (`tigervnc-standalone-server`), injects the correct PAM configuration so the GNOME keyring unlocks properly, and adds the `xrdp` account to the `ssl-cert` group so xrdp can read `/etc/xrdp/key.pem`. To avoid the startup black screen, it also skips the GNOME Shell overview startup animation and installs a small extension that forces a first compositor frame when the Shell never presents one.

### Key Script Features
* **Idempotent Execution:** The script checks if configurations are already applied before modifying files. It is safe to re-run if you think something broke.
* **Active Session Guardrail:** If you accidentally run this script while actively connected via an Enhanced Session, it will detect the `xrdp-chansrv` process and abort. Restarting XRDP while inside it causes a "zombie" session lock, so the script prevents you from nuking your own desktop.
* **Dynamic Resolution & Ultrawide Support:** Because the display transport is properly negotiated, you can use the Hyper-V slider to scale the VM to your monitor's exact native resolution.
* **Startup Black Screen Fix:** Disables the GNOME Shell 46 overview startup animation and ships a no-op-on-healthy-sessions extension (`xrdp-startup-frame@local`) that forces one compositor frame when the Shell would otherwise stay black with only a cursor. More information about this issue, see [this](https://bugs.launchpad.net/bugs/2175432).

## Prerequisites
1.  A **Generation 2** Hyper-V Virtual Machine.
2.  In the VM Settings under **Security**, you MUST check **Enable Secure Boot** and change the Template to **Microsoft UEFI Certificate Authority**. (Without this, the Ubuntu ISO will not boot).
3.  Installed from the standard, official Ubuntu Desktop 24.04 ISO (Do NOT use Hyper-V's 'Quick Create' feature).
4.  During Ubuntu installation, **Require my password to log in** MUST be checked. XRDP will not work with auto-login.
5.  Your Hyper-V host must have Enhanced Session Mode allowed in its settings. You can enable this via an Admin PowerShell on Windows:
    ```powershell
    Set-VMHost -EnableEnhancedSessionMode $true
    Set-VM -VMName "Your_VM_Name" -EnhancedSessionTransportType HvSocket
    ```

## Usage
**CRITICAL:** You must run it from the Basic Session console or via SSH.

1. Boot your VM and log in using the Basic Session (the standard Hyper-V window).
2. Open your terminal and run the one-line install command:
    ```bash
    wget -qO- https://raw.githubusercontent.com/Arelius-D/ubuntu-24.04-hyperv-enhanced-session/main/setup_hyperv_2404.sh | sudo bash
    ```
    *(Alternatively, you can manually download `setup_hyperv_2404.sh`, make it executable with `chmod +x`, and run it with `sudo ./setup_hyperv_2404.sh`)*
3. **Cold Boot:** Once the script completes, a simple reboot is not enough for the new kernel modules (`hv_sock`) to initialize correctly. You must completely power off the VM:
    ```bash
    sudo poweroff
    ```
4. Start the VM again from Hyper-V Manager. You should now be prompted with the Enhanced Session resolution slider. If you don't get this behavior, simply press the icon from the top menu bar in the VM main window. Log in using the `Xvnc` session drop-down, followed by your username and password.

## Current Limitations / TODO
* **Startup Workarounds:** The overview animation is skipped at login, and the frame fix uses the private `ClutterStageView.schedule_update_now()` API, so it is tested on GNOME Shell 46.0 only. You can disable it with `gnome-extensions disable xrdp-startup-frame@local`. 
* **Fractional Scaling:** The `Xvnc` backend does not implement RandR CRTC transforms (`RRSetCrtcTransform` fails with `BadValue`), so GNOME's X11 fractional scaling cannot work. Choosing 125%/150%/175% is clamped to an integer scale (usually 200%) with a brief window resize. To hide the non-functional options, run `gsettings set org.gnome.mutter experimental-features "[]"`.
* **TLS:** Adding `xrdp` to `ssl-cert` clears the `Cannot read private key file /etc/xrdp/key.pem` error, but the script keeps `security_layer=rdp`; set it to `tls` in `/etc/xrdp/xrdp.ini` if you want TLS.
* **Audio:** This script currently focuses on getting a stable, high-performance video and clipboard session running. It does not compile `pulseaudio-module-xrdp` for sound redirection.
* **Polkit Color Manager:** You may occasionally see a prompt asking for authentication to "create a color managed device" upon login. This is a known harmless quirk that can be dismissed. (Has never happened to me, but worth mentioning).
