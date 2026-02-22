# VoiceSource

VoiceSource is a high-integrity, distributed communication platform designed for sovereignty and secure data exchange. It leverages peer-to-peer networking and hardware-backed security principles to provide a "Signal-like" experience with greater emphasis on decentralized infrastructure.

> [!IMPORTANT]
> **Status: Work in Progress**
> This project is currently in the active development and scaffolding phase. It is not yet feature-complete or recommended for production use.

## 🏗 Architecture Overview

VoiceSource is built with a modular, multi-language architecture to balance performance, security, and cross-platform compatibility:

### 🧠 Nerve Center (Rust)
The core networking layer, built in Rust. It utilizes **Iroh** for robust, P2P connectivity, ensuring your data moves through a resilient and sovereign network path.

### 🛡 Citadel (Security & Storage)
The centralized security broker.
- **Daemon**: A background process (Python/Rust) that manages the secure vault, capability minting, and security policies.
- **Storage**: SQLCipher-backed encrypted vaults for messages, contacts, and metadata.
- **Security Features**: Built-in support for Duress pins, device revocation, and PAKE-based pairing.

### 📡 Scout (Mobile/Desktop UI)
The user-facing interface built with **Flutter**.
- Provides a unified communication experience across Windows, Android, and iOS.
- Communicates with the Citadel daemon via a secure bridge for high-integrity operations.

## 🗺 Roadmap

VoiceSource follows a rigorous development path from core scaffolding to decentralized production.

### 🧱 Foundation (Phases 1-7)
- **P1 Nerve Center**: Core Rust networking and basic Iroh integration.
- **P2 Citadel**: Security broker daemon, SQLCipher storage, and initial Flutter bridge.
- **P3 Scout**: Cross-platform mobile/desktop client scaffolding.
- **P4 Magic Link**: PAKE-based device pairing and certificate management.
- **P5 Silent Port**: Line health monitoring and background sync protocols.
- **P6 Security Review**: Comprehensive audit and release gate validation.
- **P7 Product Hardening**: Feature parity across platforms and final protocol stability.

### 🚀 Advanced Roadmap (Current Focus)

#### Phase 8: Network Anonymity (I2P)
Routing all Iroh traffic through the **I2P SAM Bridge** for total IP obfuscation.

#### Phase 9: Replicated Community State
Discord-like "Servers" using **Iroh Docs** CRDTs with OCap-based capability enforcement.

#### Phase 10: High-Latency Voice
Optimized voice streaming via **Iroh Datagrams** specifically tuned for I2P network characteristics.

#### Phase 11: UI/UX & Offline Sync
Multi-server navigation in Flutter and local-first SQLCipher sync for mobile edge cases.

#### Phase 12: Always-On Seeder
Headless `citadel_daemon_cli` for 24/7 community persistence on VPS/Raspberry Pi.

## 🛠 For Developers

The codebase is organized as follows:
- `/rust`: The core P2P and security bridge implementation.
- `/citadel`: The security broker daemon and desktop components.
- `/scout`: The mobile communication client.
- `/proto`: Protocol definitions.

### Prerequisites
- Rust (Stable)
- Flutter SDK
- Python 3.10+ (for Citadel Daemon)

## 📄 License
Check back for license details as the project reaches a stable release.
