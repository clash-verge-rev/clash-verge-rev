use crate::{
    config::PrfItem,
    utils::{dirs, help},
};
use clash_verge_config_render::{ChainItem, ChainType, SeqMap};
use parking_lot::Mutex;
use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::sync::{Arc, LazyLock};
use std::time::SystemTime;
use tokio::fs;

struct CachedChain {
    mtime: SystemTime,
    len: u64,
    item: Arc<ChainItem>,
}

#[derive(Default)]
struct ChainCache {
    entries: HashMap<PathBuf, CachedChain>,
    generation: u64,
}

static CHAIN_CACHE: LazyLock<Mutex<ChainCache>> = LazyLock::new(Mutex::default);

pub(crate) fn invalidate_chain_item(path: &Path) {
    let removed = {
        let mut cache = CHAIN_CACHE.lock();
        cache.generation = cache.generation.wrapping_add(1);
        cache.entries.remove(path)
    };
    drop(removed);
}

pub(super) async fn load_chain_item(item: &PrfItem) -> Option<Arc<ChainItem>> {
    let itype = item.itype.as_ref()?.as_str();
    let file = item.file.as_ref()?;
    let path = dirs::app_profiles_dir().ok()?.join(file.as_str());

    let generation = CHAIN_CACHE.lock().generation;
    let meta = fs::metadata(&path).await.ok()?;
    let (mtime, len) = (meta.modified().ok()?, meta.len());
    if let Some(cached) = CHAIN_CACHE.lock().entries.get(&path)
        && cached.mtime == mtime
        && cached.len == len
    {
        return Some(Arc::clone(&cached.item));
    }

    let data = match itype {
        "script" => ChainType::Script(fs::read_to_string(&path).await.ok()?.into()),
        "merge" => ChainType::Merge(help::read_mapping(&path).await.ok()?),
        "rules" | "proxies" | "groups" => {
            let seq_map = help::read_yaml::<SeqMap>(&path).await.ok()?;
            match itype {
                "rules" => ChainType::Rules(seq_map),
                "proxies" => ChainType::Proxies(seq_map),
                _ => ChainType::Groups(seq_map),
            }
        }
        _ => return None,
    };
    let loaded = Arc::new(ChainItem {
        uid: item.uid.clone().unwrap_or_default(),
        data,
    });

    let removed = {
        let mut cache = CHAIN_CACHE.lock();
        if cache.generation != generation {
            return Some(loaded);
        }
        cache.entries.insert(
            path,
            CachedChain {
                mtime,
                len,
                item: Arc::clone(&loaded),
            },
        )
    };
    drop(removed);
    Some(loaded)
}
