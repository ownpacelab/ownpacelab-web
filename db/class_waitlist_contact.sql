alter table public.class_waitlist
  add column contact_method text,
  add column contact_value text,
  add constraint class_waitlist_contact_required check (
    contact_method is not null and contact_value is not null
    and case contact_method
      when 'email' then char_length(contact_value) <= 254
        and contact_value ~ '^[^[:space:]@]+@[^[:space:]@]+[.][^[:space:]@]+$'
      when 'phone' then contact_value ~ '^[+]?[0-9]{8,15}$'
      else false
    end
  ) not valid;

grant insert (contact_method, contact_value), update (contact_method, contact_value)
on public.class_waitlist to authenticated;

create index class_waitlist_created_idx on public.class_waitlist(created_at desc, member_id, program);
