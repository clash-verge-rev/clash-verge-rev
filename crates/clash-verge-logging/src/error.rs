#[derive(Debug, thiserror::Error)]
pub enum LoggerError {
    #[error(transparent)]
    Pipeline(Box<dyn std::error::Error + Send + Sync>),
    #[error(transparent)]
    Sidecar(#[from] flexi_logger::FlexiLoggerError),
    #[error("failed to get tracing pipeline, make sure it init")]
    PipelineUnavailable,
    #[error("failed to reset log writer: {0}")]
    ResetWriter(String),
}
