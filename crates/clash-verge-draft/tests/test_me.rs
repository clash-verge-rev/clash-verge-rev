use std::{
    pin::pin,
    sync::{
        Arc,
        atomic::{AtomicBool, Ordering},
    },
    task::{Context, Poll, Wake, Waker},
};

use clash_verge_draft::{Draft, DraftBusy, DraftConflict, DraftTransaction};
use tokio::sync::{Notify, oneshot};

#[derive(Clone, Debug, Default, PartialEq)]
struct Config {
    enabled: bool,
    port: u16,
}

#[test]
fn edits_can_be_committed_or_discarded() {
    let draft = Draft::new(Config {
        enabled: false,
        port: 7897,
    });

    draft.edit_draft(|config| config.enabled = true);
    assert!(!draft.committed_snapshot().enabled);
    assert!(draft.latest_snapshot().enabled);
    draft.apply();
    assert!(draft.committed_snapshot().enabled);

    draft.edit_draft(|config| config.port = 9090);
    draft.discard();
    assert_eq!(draft.latest_snapshot().port, 7897);
}

#[tokio::test]
async fn async_updates_are_serialized() -> Result<(), Box<dyn std::error::Error>> {
    let draft = Arc::new(Draft::new(0_u8));
    let mut updates = Vec::new();

    for _ in 0..16 {
        let draft = Arc::clone(&draft);
        updates.push(tokio::spawn(async move {
            draft
                .try_update_committed(|value| async move {
                    tokio::task::yield_now().await;
                    Ok::<_, DraftConflict>((value + 1, ()))
                })
                .await
        }));
    }
    for update in updates {
        update.await??;
    }

    assert_eq!(**draft.committed_snapshot(), 16);
    Ok(())
}

#[tokio::test]
async fn async_update_rejects_a_changed_committed_value() -> Result<(), Box<dyn std::error::Error>> {
    let draft = Arc::new(Draft::new(Config::default()));
    let started = Arc::new(Notify::new());
    let finish = Arc::new(Notify::new());
    let update = {
        let draft = Arc::clone(&draft);
        let started = Arc::clone(&started);
        let finish = Arc::clone(&finish);
        tokio::spawn(async move {
            draft
                .try_update_committed(|mut config| async move {
                    started.notify_one();
                    finish.notified().await;
                    config.enabled = true;
                    Ok::<_, DraftConflict>((config, ()))
                })
                .await
        })
    };

    started.notified().await;
    draft.edit_draft(|config| config.port = 7897);
    draft.apply();
    finish.notify_one();

    assert_eq!(update.await?, Err(DraftConflict));
    assert!(!draft.committed_snapshot().enabled);
    assert_eq!(draft.committed_snapshot().port, 7897);
    Ok(())
}

#[test]
fn parked_async_update_is_woken_after_optimistic_conflict() {
    #[derive(Default)]
    struct WakeFlag(AtomicBool);

    impl Wake for WakeFlag {
        fn wake(self: Arc<Self>) {
            self.0.store(true, Ordering::Relaxed);
        }
    }

    let draft = Draft::new(1);
    let (finish, finished) = oneshot::channel();
    let mut owner = pin!(draft.try_update_committed(|value| async move {
        finished.await.expect("owner completion signal");
        Ok::<_, DraftConflict>((value + 10, ()))
    }));
    let mut owner_context = Context::from_waker(Waker::noop());
    assert!(owner.as_mut().poll(&mut owner_context).is_pending());

    let wake_flag = Arc::new(WakeFlag::default());
    let waker = Waker::from(Arc::clone(&wake_flag));
    let mut waiter_context = Context::from_waker(&waker);
    let mut waiter =
        pin!(draft.try_update_committed(|value| async move { Ok::<_, DraftConflict>((value + 1, value)) }));

    // The fast retry wakes once before the waiter parks on Notify.
    assert!(waiter.as_mut().poll(&mut waiter_context).is_pending());
    assert!(wake_flag.0.swap(false, Ordering::Relaxed), "fast retry did not wake");
    assert!(waiter.as_mut().poll(&mut waiter_context).is_pending());
    assert!(!wake_flag.0.load(Ordering::Relaxed), "waiter did not park");

    draft.edit_draft(|value| *value = 7);
    draft.apply();
    assert!(finish.send(()).is_ok());
    assert!(matches!(owner.as_mut().poll(&mut owner_context), Poll::Ready(Err(_))));
    assert_eq!(**draft.committed_snapshot(), 7);
    assert!(wake_flag.0.load(Ordering::Relaxed), "parked waiter was not notified");
    assert!(matches!(waiter.as_mut().poll(&mut waiter_context), Poll::Ready(Ok(7))));
    assert_eq!(**draft.committed_snapshot(), 8);
}

#[test]
fn transaction_commits_every_layer() -> Result<(), DraftBusy> {
    let first = Draft::new(1_u8);
    let second = Draft::new(String::from("a"));
    let transaction = DraftTransaction::begin(vec![&first, &second])?;

    first.edit_draft(|value| *value = 2);
    second.edit_draft(|value| *value = String::from("b"));
    transaction.commit();

    assert_eq!(**first.committed_snapshot(), 2);
    assert_eq!(**second.committed_snapshot(), "b");
    Ok(())
}

#[test]
fn dropped_transaction_rolls_every_layer_back() -> Result<(), DraftBusy> {
    let first = Draft::new(1_u8);
    let second = Draft::new(String::from("a"));

    {
        let _transaction = DraftTransaction::begin(vec![&first, &second])?;
        first.edit_draft(|value| *value = 2);
        second.edit_draft(|value| *value = String::from("b"));
    }

    assert_eq!(**first.latest_snapshot(), 1);
    assert_eq!(**second.latest_snapshot(), "a");
    Ok(())
}

#[test]
fn transaction_claims_are_exclusive_and_release_partial_claims() -> Result<(), DraftBusy> {
    let first = Draft::new(1_u8);
    let second = Draft::new(2_u16);
    let held = DraftTransaction::begin(vec![&second])?;

    let busy = DraftTransaction::begin(vec![&first, &second])
        .err()
        .expect("transaction claimed an already-held layer");
    let layer = std::any::type_name::<u16>();
    assert_eq!(busy.layer, layer);
    assert!(busy.to_string().contains(layer));
    let available = DraftTransaction::begin(vec![&first])?;

    drop(available);
    drop(held);
    assert!(DraftTransaction::begin(vec![&second]).is_ok());
    Ok(())
}
