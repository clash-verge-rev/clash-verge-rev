import { alpha, Box, styled } from '@mui/material'

export const TestBox = styled(Box)(({ theme }) => {
  const { mode, primary, text } = theme.palette
  const light = mode === 'light'

  return {
    position: 'relative',
    width: '100%',
    display: 'block',
    cursor: 'pointer',
    textAlign: 'left',
    borderRadius: 8,
    boxShadow: theme.shadows[1],
    padding: '8px 16px',
    boxSizing: 'border-box',
    backgroundColor: alpha(primary.main, light ? 0.05 : 0.08),
    color: light ? text.secondary : alpha(text.secondary, 0.65),
    transition: 'background-color 0.3s, box-shadow 0.3s',
    '&:hover': {
      backgroundColor: alpha(primary.main, light ? 0.1 : 0.15),
      boxShadow: theme.shadows[2],
    },
  }
})
