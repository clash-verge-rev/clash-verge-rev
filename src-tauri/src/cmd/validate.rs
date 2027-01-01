use crate::core::notify::NoticeStatus;
use crate::core::{
    handle,
    validate::{ValidationErrorKind, ValidationOutcome},
};
use clash_verge_logging::{Type, logging};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ValidationNoticeTarget {
    Runtime,
    Merge,
    Script,
}

const fn notice_key(kind: ValidationErrorKind, target: ValidationNoticeTarget) -> NoticeStatus {
    use ValidationErrorKind as Kind;
    use ValidationNoticeTarget::{Merge, Runtime, Script};

    match (kind, target) {
        (Kind::FileMissing, _) => NoticeStatus::ConfigValidateFileNotFound,
        (Kind::FileRead | Kind::YamlSyntax | Kind::YamlMapping, Script) => NoticeStatus::ConfigValidateScriptError,
        (Kind::FileRead, _) => NoticeStatus::ConfigValidateYamlReadError,
        (Kind::YamlSyntax, Merge) => NoticeStatus::ConfigValidateMergeSyntaxError,
        (Kind::YamlSyntax, Runtime) => NoticeStatus::ConfigValidateYamlSyntaxError,
        (Kind::YamlMapping, Merge) => NoticeStatus::ConfigValidateMergeMappingError,
        (Kind::YamlMapping, Runtime) => NoticeStatus::ConfigValidateYamlMappingError,
        (Kind::ScriptSyntax, _) => NoticeStatus::ConfigValidateScriptSyntaxError,
        (Kind::ScriptMissingMain, _) => NoticeStatus::ConfigValidateScriptMissingMain,
        (Kind::ProcessTerminated, _) => NoticeStatus::ConfigValidateProcessTerminated,
        (Kind::CoreRejected | Kind::Timeout, _) => NoticeStatus::ConfigValidateError,
    }
}

pub fn handle_validation_notice(outcome: &ValidationOutcome, target: ValidationNoticeTarget, file_type: &str) {
    match outcome {
        ValidationOutcome::Invalid { kind, message } => {
            let status = notice_key(*kind, target);
            logging!(warn, Type::Config, "{} 验证失败: {}", file_type, message);
            handle::Handle::notice(status, message.as_str());
        }
        ValidationOutcome::Busy | ValidationOutcome::Skipped { .. } => {
            let message = outcome.to_string();
            logging!(warn, Type::Config, "{} 验证跳过: {}", file_type, message);
            handle::Handle::notice(NoticeStatus::ConfigValidateError, message.as_str());
        }
        ValidationOutcome::Valid => {}
    }
}
