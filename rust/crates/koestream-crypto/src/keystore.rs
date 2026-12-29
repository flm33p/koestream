use std::collections::HashMap;
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::RwLock;

use zeroize::Zeroizing;

use crate::aead::{decrypt_generic_payload, encrypt_generic_payload};
use crate::error::CryptoError;
use crate::hybrid_pqc::NodeIdentity;
use crate::types::TrustedPeer;

const IDENTITY_SEED_KEY: &str = "identity_master_seed_v1";
const TRUSTED_PEERS_KEY: &str = "trusted_peers_v1";
const PEER_ID_KEY: &str = "node_peer_id_v1";

/// Abstraction over OS-native secret storage (DPAPI, Secret Service, Android Keystore).
pub trait SecretStore: Send + Sync {
    fn store_secret(&self, key: &str, value: &[u8]) -> Result<(), CryptoError>;
    fn load_secret(&self, key: &str) -> Result<Option<Zeroizing<Vec<u8>>>, CryptoError>;
    fn delete_secret(&self, key: &str) -> Result<(), CryptoError>;
}

impl SecretStore for Box<dyn SecretStore> {
    fn store_secret(&self, key: &str, value: &[u8]) -> Result<(), CryptoError> {
        (**self).store_secret(key, value)
    }

    fn load_secret(&self, key: &str) -> Result<Option<Zeroizing<Vec<u8>>>, CryptoError> {
        (**self).load_secret(key)
    }

    fn delete_secret(&self, key: &str) -> Result<(), CryptoError> {
        (**self).delete_secret(key)
    }
}

/// In-memory [`SecretStore`] for unit tests and ephemeral sessions.
#[derive(Debug, Default)]
pub struct MemorySecretStore {
    entries: RwLock<HashMap<String, Zeroizing<Vec<u8>>>>,
}

impl MemorySecretStore {
    pub fn new() -> Self {
        Self::default()
    }
}

impl SecretStore for MemorySecretStore {
    fn store_secret(&self, key: &str, value: &[u8]) -> Result<(), CryptoError> {
        let mut guard = self
            .entries
            .write()
            .map_err(|_| CryptoError::KeystoreError("lock poisoned".into()))?;
        guard.insert(key.to_string(), Zeroizing::new(value.to_vec()));
        Ok(())
    }

    fn load_secret(&self, key: &str) -> Result<Option<Zeroizing<Vec<u8>>>, CryptoError> {
        let guard = self
            .entries
            .read()
            .map_err(|_| CryptoError::KeystoreError("lock poisoned".into()))?;
        Ok(guard.get(key).cloned())
    }

    fn delete_secret(&self, key: &str) -> Result<(), CryptoError> {
        let mut guard = self
            .entries
            .write()
            .map_err(|_| CryptoError::KeystoreError("lock poisoned".into()))?;
        guard.remove(key);
        Ok(())
    }
}

type StoreCallback = Box<dyn Fn(&str, &[u8]) -> Result<(), CryptoError> + Send + Sync>;
type LoadCallback = Box<dyn Fn(&str) -> Result<Option<Vec<u8>>, CryptoError> + Send + Sync>;
type DeleteCallback = Box<dyn Fn(&str) -> Result<(), CryptoError> + Send + Sync>;

/// Callback-backed [`SecretStore`] used to bridge Android Keystore via JNI.
pub struct CallbackSecretStore {
    on_store: StoreCallback,
    on_load: LoadCallback,
    on_delete: DeleteCallback,
}

impl CallbackSecretStore {
    pub fn new(on_store: StoreCallback, on_load: LoadCallback, on_delete: DeleteCallback) -> Self {
        Self {
            on_store,
            on_load,
            on_delete,
        }
    }
}

impl SecretStore for CallbackSecretStore {
    fn store_secret(&self, key: &str, value: &[u8]) -> Result<(), CryptoError> {
        (self.on_store)(key, value)
    }

    fn load_secret(&self, key: &str) -> Result<Option<Zeroizing<Vec<u8>>>, CryptoError> {
        Ok((self.on_load)(key)?.map(Zeroizing::new))
    }

    fn delete_secret(&self, key: &str) -> Result<(), CryptoError> {
        (self.on_delete)(key)
    }
}

/// Encrypted file-backed [`SecretStore`] using ChaCha20-Poly1305 and atomic writes.
pub struct EncryptedFileSecretStore {
    dir: PathBuf,
    wrapping_key: Zeroizing<[u8; 32]>,
}

impl EncryptedFileSecretStore {
    /// Creates a store rooted at `dir` encrypted with `wrapping_key`.
    pub fn new(dir: PathBuf, wrapping_key: [u8; 32]) -> Result<Self, CryptoError> {
        fs::create_dir_all(&dir)
            .map_err(|e| CryptoError::KeystoreError(format!("create keystore dir failed: {e}")))?;
        Ok(Self {
            dir,
            wrapping_key: Zeroizing::new(wrapping_key),
        })
    }

    fn secret_path(&self, key: &str) -> Result<PathBuf, CryptoError> {
        let name = sanitize_key(key)?;
        Ok(self.dir.join(format!("{name}.ks")))
    }
}

impl SecretStore for EncryptedFileSecretStore {
    fn store_secret(&self, key: &str, value: &[u8]) -> Result<(), CryptoError> {
        let path = self.secret_path(key)?;
        let ciphertext = encrypt_generic_payload(&self.wrapping_key, value)?;
        write_file_atomic(&path, &ciphertext)
    }

    fn load_secret(&self, key: &str) -> Result<Option<Zeroizing<Vec<u8>>>, CryptoError> {
        let path = self.secret_path(key)?;
        if !path.exists() {
            return Ok(None);
        }
        let raw = fs::read(&path)
            .map_err(|e| CryptoError::KeystoreError(format!("read secret failed: {e}")))?;
        let plaintext = decrypt_generic_payload(&self.wrapping_key, &raw)?;
        Ok(Some(Zeroizing::new(plaintext)))
    }

    fn delete_secret(&self, key: &str) -> Result<(), CryptoError> {
        let path = self.secret_path(key)?;
        if path.exists() {
            fs::remove_file(&path)
                .map_err(|e| CryptoError::KeystoreError(format!("delete secret failed: {e}")))?;
        }
        Ok(())
    }
}

/// Windows DPAPI-backed [`SecretStore`] storing blobs encrypted for the current OS user.
#[cfg(target_os = "windows")]
pub struct WindowsDpapiStore {
    dir: PathBuf,
}

#[cfg(target_os = "windows")]
impl WindowsDpapiStore {
    /// Uses `%LOCALAPPDATA%\KoeStream\keystore`.
    pub fn default_dir() -> Result<Self, CryptoError> {
        let base = std::env::var_os("LOCALAPPDATA")
            .map(PathBuf::from)
            .ok_or_else(|| CryptoError::KeystoreError("LOCALAPPDATA is not set".into()))?;
        Self::with_directory(base.join("KoeStream").join("keystore"))
    }

    /// Creates a DPAPI store rooted at `dir`.
    pub fn with_directory(dir: PathBuf) -> Result<Self, CryptoError> {
        fs::create_dir_all(&dir)
            .map_err(|e| CryptoError::KeystoreError(format!("create DPAPI dir failed: {e}")))?;
        Ok(Self { dir })
    }

    fn secret_path(&self, key: &str) -> Result<PathBuf, CryptoError> {
        let name = sanitize_key(key)?;
        Ok(self.dir.join(format!("{name}.dpapi")))
    }

    #[allow(unsafe_code)]
    fn dpapi_protect(plaintext: &[u8]) -> Result<Vec<u8>, CryptoError> {
        use windows_sys::Win32::Foundation::LocalFree;
        use windows_sys::Win32::Security::Cryptography::{
            CryptProtectData, CRYPTPROTECT_UI_FORBIDDEN, CRYPT_INTEGER_BLOB,
        };

        let in_blob = CRYPT_INTEGER_BLOB {
            cbData: u32::try_from(plaintext.len())
                .map_err(|_| CryptoError::KeystoreError("secret too large for DPAPI".into()))?,
            pbData: plaintext.as_ptr().cast_mut(),
        };
        let mut out_blob = CRYPT_INTEGER_BLOB {
            cbData: 0,
            pbData: std::ptr::null_mut(),
        };

        // SAFETY: `in_blob` points to `plaintext` for the duration of the synchronous call,
        // `out_blob` is populated by Windows on success and freed via `LocalFree` below.
        let ok = unsafe {
            CryptProtectData(
                &in_blob,
                std::ptr::null(),
                std::ptr::null(),
                std::ptr::null(),
                std::ptr::null(),
                CRYPTPROTECT_UI_FORBIDDEN,
                &mut out_blob,
            )
        };
        if ok == 0 {
            return Err(CryptoError::KeystoreError("CryptProtectData failed".into()));
        }

        // SAFETY: `CryptProtectData` succeeded and returned `cbData` valid bytes at `pbData`.
        let protected = unsafe {
            std::slice::from_raw_parts(out_blob.pbData, out_blob.cbData as usize).to_vec()
        };
        // SAFETY: `out_blob.pbData` was allocated by `CryptProtectData` and must be freed with `LocalFree`.
        unsafe {
            LocalFree(out_blob.pbData.cast());
        }
        Ok(protected)
    }

    #[allow(unsafe_code)]
    fn dpapi_unprotect(protected: &[u8]) -> Result<Zeroizing<Vec<u8>>, CryptoError> {
        use windows_sys::Win32::Foundation::LocalFree;
        use windows_sys::Win32::Security::Cryptography::{
            CryptUnprotectData, CRYPTPROTECT_UI_FORBIDDEN, CRYPT_INTEGER_BLOB,
        };

        let in_blob = CRYPT_INTEGER_BLOB {
            cbData: u32::try_from(protected.len())
                .map_err(|_| CryptoError::KeystoreError("DPAPI blob too large".into()))?,
            pbData: protected.as_ptr().cast_mut(),
        };
        let mut out_blob = CRYPT_INTEGER_BLOB {
            cbData: 0,
            pbData: std::ptr::null_mut(),
        };

        // SAFETY: `in_blob` points to `protected` for the duration of the synchronous call,
        // `out_blob` is populated by Windows on success and freed via `LocalFree` below.
        let ok = unsafe {
            CryptUnprotectData(
                &in_blob,
                std::ptr::null_mut(),
                std::ptr::null(),
                std::ptr::null(),
                std::ptr::null(),
                CRYPTPROTECT_UI_FORBIDDEN,
                &mut out_blob,
            )
        };
        if ok == 0 {
            return Err(CryptoError::KeystoreError(
                "CryptUnprotectData failed".into(),
            ));
        }

        // SAFETY: `CryptUnprotectData` succeeded and returned `cbData` valid bytes at `pbData`.
        let slice =
            unsafe { std::slice::from_raw_parts(out_blob.pbData, out_blob.cbData as usize) };
        let plaintext = Zeroizing::new(slice.to_vec());
        // SAFETY: `out_blob.pbData` was allocated by `CryptUnprotectData` and must be freed with `LocalFree`.
        unsafe {
            LocalFree(out_blob.pbData.cast());
        }
        Ok(plaintext)
    }
}

#[cfg(target_os = "windows")]
impl SecretStore for WindowsDpapiStore {
    fn store_secret(&self, key: &str, value: &[u8]) -> Result<(), CryptoError> {
        let path = self.secret_path(key)?;
        let protected = Self::dpapi_protect(value)?;
        write_file_atomic(&path, &protected)
    }

    fn load_secret(&self, key: &str) -> Result<Option<Zeroizing<Vec<u8>>>, CryptoError> {
        let path = self.secret_path(key)?;
        if !path.exists() {
            return Ok(None);
        }
        let protected = fs::read(&path)
            .map_err(|e| CryptoError::KeystoreError(format!("read DPAPI file failed: {e}")))?;
        Ok(Some(Self::dpapi_unprotect(&protected)?))
    }

    fn delete_secret(&self, key: &str) -> Result<(), CryptoError> {
        let path = self.secret_path(key)?;
        if path.exists() {
            fs::remove_file(&path).map_err(|e| {
                CryptoError::KeystoreError(format!("delete DPAPI file failed: {e}"))
            })?;
        }
        Ok(())
    }
}

/// Linux Secret Service (`keyring`) store with an encrypted local-file fallback
/// for headless or minimal desktops without D-Bus Secret Service.
#[cfg(target_os = "linux")]
pub struct LinuxKeyringStore {
    service: String,
    fallback: EncryptedFileSecretStore,
}

#[cfg(target_os = "linux")]
impl LinuxKeyringStore {
    pub fn new() -> Result<Self, CryptoError> {
        let base = std::env::var_os("XDG_DATA_HOME")
            .map(PathBuf::from)
            .or_else(|| std::env::var_os("HOME").map(|h| PathBuf::from(h).join(".local/share")))
            .ok_or_else(|| CryptoError::KeystoreError("XDG_DATA_HOME/HOME not set".into()))?;
        let dir = base.join("koestream").join("keystore");
        let wrapping_key = load_or_create_local_wrapping_key(&dir)?;
        Ok(Self {
            service: "koestream".to_string(),
            fallback: EncryptedFileSecretStore::new(dir, wrapping_key)?,
        })
    }
}

#[cfg(target_os = "linux")]
impl SecretStore for LinuxKeyringStore {
    fn store_secret(&self, key: &str, value: &[u8]) -> Result<(), CryptoError> {
        let encoded = hex::encode(value);
        match keyring::Entry::new(&self.service, key).and_then(|e| e.set_password(&encoded)) {
            Ok(()) => Ok(()),
            Err(_) => self.fallback.store_secret(key, value),
        }
    }

    fn load_secret(&self, key: &str) -> Result<Option<Zeroizing<Vec<u8>>>, CryptoError> {
        if let Ok(entry) = keyring::Entry::new(&self.service, key) {
            match entry.get_password() {
                Ok(hex_str) => {
                    let bytes = hex::decode(hex_str.trim())
                        .map_err(|e| CryptoError::InvalidHex(e.to_string()))?;
                    return Ok(Some(Zeroizing::new(bytes)));
                }
                Err(keyring::Error::NoEntry) => {}
                Err(_) => {}
            }
        }
        self.fallback.load_secret(key)
    }

    fn delete_secret(&self, key: &str) -> Result<(), CryptoError> {
        if let Ok(entry) = keyring::Entry::new(&self.service, key) {
            let _ = entry.delete_credential();
        }
        self.fallback.delete_secret(key)
    }
}

#[cfg(target_os = "linux")]
fn load_or_create_local_wrapping_key(dir: &Path) -> Result<[u8; 32], CryptoError> {
    use rand::rngs::OsRng;
    use rand::RngCore;
    fs::create_dir_all(dir)
        .map_err(|e| CryptoError::KeystoreError(format!("create keystore dir failed: {e}")))?;
    let key_path = dir.join(".wrapping.key");
    if key_path.exists() {
        let bytes = fs::read(&key_path)
            .map_err(|e| CryptoError::KeystoreError(format!("read wrapping key failed: {e}")))?;
        return bytes
            .try_into()
            .map_err(|v: Vec<u8>| CryptoError::InvalidKeyLength {
                expected: 32,
                actual: v.len(),
            });
    }
    let mut key = [0u8; 32];
    OsRng.fill_bytes(&mut key);
    write_file_atomic(&key_path, &key)?;
    Ok(key)
}

/// Opens the platform's default OS-native [`SecretStore`].
pub fn default_os_store() -> Result<Box<dyn SecretStore>, CryptoError> {
    #[cfg(target_os = "windows")]
    {
        Ok(Box::new(WindowsDpapiStore::default_dir()?))
    }
    #[cfg(target_os = "linux")]
    {
        Ok(Box::new(LinuxKeyringStore::new()?))
    }
    #[cfg(not(any(target_os = "windows", target_os = "linux")))]
    {
        Err(CryptoError::KeystoreError(
            "no default OS keystore configured for this platform".into(),
        ))
    }
}

/// High-level persistence helper for the node identity seed and trusted peer list.
pub struct IdentityStore<S: SecretStore> {
    store: S,
}

impl<S: SecretStore> IdentityStore<S> {
    pub fn new(store: S) -> Self {
        Self { store }
    }

    pub fn into_inner(self) -> S {
        self.store
    }

    /// Loads the persisted node peer ID, or persists `preferred` (or a generated ID) if absent.
    pub fn load_or_create_peer_id(&self, preferred: &str) -> Result<String, CryptoError> {
        if let Some(bytes) = self.store.load_secret(PEER_ID_KEY)? {
            if let Ok(s) = std::str::from_utf8(bytes.as_slice()) {
                let trimmed = s.trim();
                if !trimmed.is_empty() {
                    return Ok(trimmed.to_string());
                }
            }
        }

        let trimmed_pref = preferred.trim();
        let peer_id = if !trimmed_pref.is_empty() {
            trimmed_pref.to_string()
        } else {
            use rand::rngs::OsRng;
            use rand::RngCore;
            let mut rnd = [0u8; 4];
            OsRng.fill_bytes(&mut rnd);
            format!("koe-{}", hex::encode(rnd))
        };
        self.store.store_secret(PEER_ID_KEY, peer_id.as_bytes())?;
        Ok(peer_id)
    }

    /// Loads the persisted [`NodeIdentity`], or generates and stores a new one if absent.
    pub fn load_or_create_identity(&self) -> Result<NodeIdentity, CryptoError> {
        if let Some(bytes) = self.store.load_secret(IDENTITY_SEED_KEY)? {
            let seed: [u8; 32] =
                bytes
                    .as_slice()
                    .try_into()
                    .map_err(|_| CryptoError::InvalidKeyLength {
                        expected: 32,
                        actual: bytes.len(),
                    })?;
            return Ok(NodeIdentity::from_master_seed(seed));
        }

        let identity = NodeIdentity::generate();
        self.store
            .store_secret(IDENTITY_SEED_KEY, identity.master_seed())?;
        Ok(identity)
    }

    /// Saves the complete trusted peer list.
    pub fn save_trusted_peers(&self, peers: &[TrustedPeer]) -> Result<(), CryptoError> {
        let json = serde_json::to_vec(peers)
            .map_err(|e| CryptoError::SerializationError(e.to_string()))?;
        self.store.store_secret(TRUSTED_PEERS_KEY, &json)
    }

    /// Loads all persisted trusted peers (returns an empty `Vec` if none exist).
    pub fn load_trusted_peers(&self) -> Result<Vec<TrustedPeer>, CryptoError> {
        match self.store.load_secret(TRUSTED_PEERS_KEY)? {
            Some(bytes) => serde_json::from_slice(&bytes)
                .map_err(|e| CryptoError::SerializationError(e.to_string())),
            None => Ok(Vec::new()),
        }
    }

    /// Inserts or updates a trusted peer by `peer_id`.
    pub fn upsert_trusted_peer(&self, peer: TrustedPeer) -> Result<(), CryptoError> {
        let mut peers = self.load_trusted_peers()?;
        if let Some(existing) = peers.iter_mut().find(|p| p.peer_id == peer.peer_id) {
            *existing = peer;
        } else {
            peers.push(peer);
        }
        self.save_trusted_peers(&peers)
    }

    /// Removes a trusted peer by `peer_id`, returning `true` if one was removed.
    pub fn remove_trusted_peer(&self, peer_id: &str) -> Result<bool, CryptoError> {
        let mut peers = self.load_trusted_peers()?;
        let before = peers.len();
        peers.retain(|p| p.peer_id != peer_id);
        let removed = peers.len() != before;
        if removed {
            self.save_trusted_peers(&peers)?;
        }
        Ok(removed)
    }
}

fn sanitize_key(key: &str) -> Result<String, CryptoError> {
    if key.is_empty()
        || !key
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || c == '_' || c == '-')
    {
        return Err(CryptoError::KeystoreError(format!(
            "invalid keystore key name: {key}"
        )));
    }
    Ok(key.to_string())
}

fn write_file_atomic(path: &Path, data: &[u8]) -> Result<(), CryptoError> {
    let tmp = path.with_extension("tmp");
    fs::write(&tmp, data)
        .map_err(|e| CryptoError::KeystoreError(format!("write temp secret failed: {e}")))?;

    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let perms = fs::Permissions::from_mode(0o600);
        let _ = fs::set_permissions(&tmp, perms);
    }

    fs::rename(&tmp, path)
        .map_err(|e| CryptoError::KeystoreError(format!("rename secret failed: {e}")))?;
    Ok(())
}
