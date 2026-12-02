-- "Brigade" is now called "Pallet" in the app. Only the default type's display name changes; table and column names stay as they are.
update public.brigade_types set name = 'Standard Pallet' where name = 'Standard Brigade';
