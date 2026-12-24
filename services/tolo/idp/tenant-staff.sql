INSERT INTO tenant_memberships (tenant_id, user_id, tenant_role, display_name)
SELECT t.id, :'staff_sub', 'staff', 'staff'
FROM tenants t
WHERE t.public_id = :'tenant_id'
ON CONFLICT (tenant_id, user_id) DO NOTHING;
