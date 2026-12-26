-- Optional. Only link an existing photo. Clients resolve it through the
-- provider's own approved posts with their usual read permissions.
alter table public.service_packages add column if not exists gallery_photo_id uuid
  references public.group_event_photos(id) on delete set null;
