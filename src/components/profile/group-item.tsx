import {
  DeleteForeverRounded,
  LowPriorityRounded,
  UndoRounded,
} from '@mui/icons-material'
import {
  Box,
  IconButton,
  ListItem,
  ListItemText,
  alpha,
  styled,
} from '@mui/material'
import { useTranslation } from 'react-i18next'

import { useIconCache } from '@/hooks/use-icon-cache'
interface Props {
  type: 'prepend' | 'original' | 'delete' | 'append'
  group: IProxyGroupConfig
  onDelete: () => void
  onEditPriority?: () => void
}

export const GroupItem = (props: Props) => {
  const { type, group, onDelete, onEditPriority } = props
  const { t } = useTranslation()
  const isSortable = type === 'prepend' || type === 'append'
  const priorityLabel = onEditPriority
    ? t('profiles.modals.groupsEditor.fallbackPriority.title', {
        name: group.name,
      })
    : undefined

  const iconCachePath = useIconCache({
    icon: group.icon,
    cacheKey: group.name.replaceAll(' ', ''),
  })

  return (
    <ListItem
      dense
      sx={({ palette }) => ({
        position: 'relative',
        background:
          type === 'original'
            ? palette.mode === 'dark'
              ? alpha(palette.background.paper, 0.3)
              : alpha(palette.grey[400], 0.3)
            : type === 'delete'
              ? alpha(palette.error.main, 0.3)
              : alpha(palette.success.main, 0.3),
        height: '100%',
        borderRadius: '8px',
      })}
    >
      {group?.icon?.trim().startsWith('http') && (
        <img
          alt={group.name}
          src={iconCachePath === '' ? group.icon : iconCachePath}
          width="32px"
          style={{ marginRight: '12px', borderRadius: '6px' }}
        />
      )}
      {group?.icon?.trim().startsWith('data') && (
        <img
          alt={group.name}
          src={group.icon}
          width="32px"
          style={{ marginRight: '12px', borderRadius: '6px' }}
        />
      )}
      {group?.icon?.trim().startsWith('<svg') && (
        <img
          alt={group.name}
          src={`data:image/svg+xml;charset=utf-8,${encodeURIComponent(group.icon)}`}
          width="32px"
          style={{ marginRight: '12px', borderRadius: '6px' }}
        />
      )}
      <ListItemText
        data-sortable-handle
        sx={{ cursor: isSortable ? 'move' : undefined }}
        primary={
          <StyledPrimary
            sx={{ textDecoration: type === 'delete' ? 'line-through' : '' }}
          >
            {group.name}
          </StyledPrimary>
        }
        secondary={
          <ListItemTextChild
            sx={{
              overflow: 'hidden',
              display: 'flex',
              alignItems: 'center',
              pt: '2px',
            }}
          >
            <Box sx={{ marginTop: '2px' }}>
              <StyledTypeBox>{group.type}</StyledTypeBox>
            </Box>
          </ListItemTextChild>
        }
        slotProps={{
          secondary: {
            sx: {
              display: 'flex',
              alignItems: 'center',
              color: '#ccc',
            },
          },
        }}
      />
      {onEditPriority && (
        <IconButton
          onClick={onEditPriority}
          aria-label={priorityLabel}
          title={priorityLabel}
        >
          <LowPriorityRounded />
        </IconButton>
      )}
      <IconButton onClick={onDelete}>
        {type === 'delete' ? <UndoRounded /> : <DeleteForeverRounded />}
      </IconButton>
    </ListItem>
  )
}

const StyledPrimary = styled('div')`
  font-size: 15px;
  font-weight: 700;
  line-height: 1.5;
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
`

const ListItemTextChild = styled('span')`
  display: block;
`

const StyledTypeBox = styled(ListItemTextChild)(({ theme }) => ({
  display: 'inline-block',
  border: '1px solid #ccc',
  borderColor: alpha(theme.palette.primary.main, 0.5),
  color: alpha(theme.palette.primary.main, 0.8),
  borderRadius: 4,
  fontSize: 10,
  padding: '0 4px',
  lineHeight: 1.5,
  marginRight: '8px',
}))
