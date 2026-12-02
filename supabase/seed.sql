-- Local development seed: one factory box you can claim from the app.
-- Serial MB-4F21, claim code CLAIM-1234 (the fake Bluetooth service reports these).
insert into
    public.device_registry (serial, claim_code_hash)
values (
        'MB-4F21',
        public.hash_secret ('CLAIM-1234')
    ) on conflict (serial) do nothing;