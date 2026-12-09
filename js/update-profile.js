const $=id=>document.getElementById(id);
const profileMessage=$('profileMessage');
const profileLoadMessage=$('profileLoadMessage');
const photoMessage=$('photoMessage');
const escapeHtml=value=>String(value??'').replaceAll('&','&amp;').replaceAll('<','&lt;').replaceAll('>','&gt;').replaceAll('"','&quot;').replaceAll("'",'&#039;');
let session=null,profile=null,positions=[],profilePositionIds=[],previewUrl=null;
const profileDraft={name:'',email:''};
const photoExtensions={'image/png':'png','image/jpeg':'jpg','image/webp':'webp'};

function photoFileError(file){
  if(!file)return 'Choose a picture to upload.';
  if(!photoExtensions[file.type])return 'Choose a PNG, JPEG, or WebP image.';
  if(file.size>5*1024*1024)return 'Choose an image no larger than 5 MB.';
  return '';
}

async function loadProfile(){
  const {data,error}=await supabaseClient.auth.getSession();
  if(error)throw error;
  session=data.session;
  if(!session){window.location.replace('index.html');return}

  const {error:bootstrapError}=await supabaseClient.rpc('bootstrap_my_account');
  if(bootstrapError)throw new Error(`Account setup failed: ${bootstrapError.message}`);
  const [{data:loadedProfile,error:profileError},{data:loadedPositions,error:positionsError}]=await Promise.all([
    supabaseClient
    .from('profiles')
    .select('name,email,role,status,musician_id')
    .eq('id',session.user.id)
    .single(),
    supabaseClient.from('positions').select('id,name,sort_order').order('sort_order')
  ]);
  if(profileError)throw new Error(`Unable to load profile: ${profileError.message}`);
  if(positionsError)throw new Error(`Unable to load positions: ${positionsError.message}`);
  profile=loadedProfile;
  if(profile.status!=='active')throw new Error('Your account is inactive. Please contact an administrator.');

  if(session.user.email&&session.user.email!==profile.email){
    const {error:syncError}=await supabaseClient.rpc('update_my_profile',{p_name:profile.name});
    if(syncError)throw new Error(`Unable to sync your confirmed email: ${syncError.message}`);
    profile.email=session.user.email;
  }
  positions=loadedPositions||[];
  if(profile.musician_id){
    const {data:assignments,error:assignmentsError}=await supabaseClient
      .from('musician_positions')
      .select('position_id')
      .eq('musician_id',profile.musician_id);
    if(assignmentsError)throw new Error(`Unable to load your positions: ${assignmentsError.message}`);
    profilePositionIds=(assignments||[]).map(item=>String(item.position_id));
  }
  $('profileName').value=profile.name||'';
  $('profileEmail').value=profile.email||'';
  $('profileRole').value=profile.role;
  profileDraft.name=$('profileName').value;
  profileDraft.email=$('profileEmail').value;
  renderProfilePositions();
  await loadProfilePhoto();
  showProfileStep(location.hash==='#step-2'?2:1);
  $('nextProfileStep').disabled=false;
  $('saveProfileButton').disabled=false;
  $('uploadPhotoButton').disabled=false;
}

function renderProfilePositions(){
  const selected=new Set(profilePositionIds);
  $('profilePositions').innerHTML=positions.map(position=>`<label class="checkbox-option"><input type="checkbox" value="${escapeHtml(position.id)}" ${selected.has(String(position.id))?'checked':''} ${profile.musician_id?'':'disabled'}><span>${escapeHtml(position.name)}</span></label>`).join('');
  $('positionsMessage').textContent=profile.musician_id
    ?'Choose at least one position.'
    :'No musician profile is linked to this account. Ask an administrator to link one before changing positions.';
}

function showProfileStep(step){
  const isStepOne=step===1;
  if(!isStepOne){
    profileDraft.name=$('profileName').value;
    profileDraft.email=$('profileEmail').value;
    $('profileReviewName').textContent=profileDraft.name;
    $('profileReviewEmail').textContent=profileDraft.email;
  }
  $('profileStep1').hidden=!isStepOne;
  $('profileStep2').hidden=isStepOne;
  $('profilePageLinks').hidden=!isStepOne;
  $('profileStepLabel').textContent=`Step ${step} of 2`;
  profileMessage.textContent='';
  if(location.hash!==`#step-${step}`)location.hash=`step-${step}`;
}

window.addEventListener('hashchange',()=>showProfileStep(location.hash==='#step-2'?2:1));

async function loadProfilePhoto(){
  const path=session.user.user_metadata?.avatar_path;
  if(!path)return;
  const {data,error}=await supabaseClient.storage.from('profile-photos').createSignedUrl(path,3600);
  if(error){photoMessage.textContent=`Unable to load profile picture: ${error.message}`;return}
  $('profilePhotoPreview').src=data.signedUrl;
  $('profilePhotoPreview').hidden=false;
}

$('nextProfileStep').addEventListener('click',()=>showProfileStep(2));
$('backProfileStep').addEventListener('click',()=>showProfileStep(1));

$('profileForm').addEventListener('submit',async event=>{
  event.preventDefault();
  if($('profileStep2').hidden){showProfileStep(2);return}
  const button=$('saveProfileButton');
  const name=profileDraft.name.trim();
  const email=profileDraft.email.trim();
  const selectedPositionIds=[...document.querySelectorAll('#profilePositions input:checked')].map(input=>input.value);
  if(profile.musician_id&&!selectedPositionIds.length){
    profileMessage.textContent='Choose at least one position.';
    return;
  }

  button.disabled=true;
  button.textContent='Saving...';
  profileMessage.textContent='Saving profile...';
  try{
    if(!name){
      const {error}=await supabaseClient.rpc('update_my_profile',{p_name:name});
      if(error)throw new Error(`Profile update failed: ${error.message}${error.code?` (${error.code})`:''}`);
      throw new Error('The server did not reject the empty name; the profile was not saved.');
    }

    let pendingEmailConfirmation=false;
    let updatedEmail=profile.email;
    if(email!==profile.email){
      const {data,error}=await supabaseClient.auth.updateUser({email});
      if(error)throw new Error(`Email update failed: ${error.message}`);
      pendingEmailConfirmation=Boolean(data.user?.new_email);
      if(!pendingEmailConfirmation)updatedEmail=data.user?.email||email;
    }
    const {error}=await supabaseClient.rpc('update_my_profile',{p_name:name});
    if(error)throw new Error(`Profile update failed: ${error.message}`);
    if(profile.musician_id){
      const current=new Set(profilePositionIds),selected=new Set(selectedPositionIds);
      const removed=[...current].filter(id=>!selected.has(id));
      const added=[...selected].filter(id=>!current.has(id));
      if(removed.length){
        const {error}=await supabaseClient.from('musician_positions').delete().eq('musician_id',profile.musician_id).in('position_id',removed);
        if(error)throw new Error(`Profile saved, but removing positions failed: ${error.message}`);
      }
      if(added.length){
        const {error}=await supabaseClient.from('musician_positions').insert(added.map(position_id=>({musician_id:profile.musician_id,position_id})));
        if(error)throw new Error(`Profile saved, but adding positions failed: ${error.message}`);
      }
      profilePositionIds=selectedPositionIds;
    }
    profile.name=name;
    if(!pendingEmailConfirmation)profile.email=updatedEmail;
    if(!pendingEmailConfirmation)$('profileEmail').value=profile.email;
    const successMessage=pendingEmailConfirmation
      ?'Profile saved. Confirm the email change using the message sent to your new address.'
      :'Profile saved.';
    try{
      sessionStorage.setItem('worshipflow.profile-save-flash',successMessage);
    }catch(error){
      throw new Error(`Profile saved, but the one-time message could not be prepared: ${error.message}`);
    }
    window.location.assign('index.html#profile');
  }catch(error){
    profileMessage.textContent=error.message;
  }finally{
    button.disabled=false;
    button.textContent='Save profile';
  }
});

$('profilePhoto').addEventListener('change',()=>{
  const file=$('profilePhoto').files[0];
  if(previewUrl)URL.revokeObjectURL(previewUrl);
  previewUrl=null;
  if(!file)return;
  const validationMessage=photoFileError(file);
  if(validationMessage){
    $('profilePhotoPreview').hidden=true;
    photoMessage.textContent='';
    return;
  }
  previewUrl=URL.createObjectURL(file);
  $('profilePhotoPreview').src=previewUrl;
  $('profilePhotoPreview').hidden=false;
  photoMessage.textContent='';
});

$('uploadPhotoButton').addEventListener('click',async()=>{
  const file=$('profilePhoto').files[0];
  if(!file){
    const validationMessage=photoFileError(file);
    console.error('Profile photo rejected:',validationMessage);
    photoMessage.textContent=validationMessage;
    return;
  }
  const button=$('uploadPhotoButton');
  button.disabled=true;
  button.textContent='Uploading...';
  photoMessage.textContent='Uploading profile picture...';
  let uploadedPath='';
  try{
    const path=`${session.user.id}/${crypto.randomUUID()}.${photoExtensions[file.type]}`;
    const previousPath=session.user.user_metadata?.avatar_path;
    const {error:uploadError}=await supabaseClient.storage.from('profile-photos').upload(path,file,{
      upsert:false,
      contentType:file.type
    });
    if(uploadError)throw uploadError;
    uploadedPath=path;
    const {data,error:signedUrlError}=await supabaseClient.storage.from('profile-photos').createSignedUrl(path,3600);
    if(signedUrlError)throw signedUrlError;
    const {error:updateError}=await supabaseClient.auth.updateUser({data:{avatar_path:path}});
    if(updateError)throw updateError;
    session.user.user_metadata={...session.user.user_metadata,avatar_path:path};
    uploadedPath='';
    $('profilePhotoPreview').src=data.signedUrl;
    let message=`Profile picture uploaded. Original file: "${file.name}". Stored path: profile-photos/${path}.`;
    if(previousPath&&previousPath!==path){
      try{
        const {error:removeError}=await supabaseClient.storage.from('profile-photos').remove([previousPath]);
        if(removeError)message+=` Previous picture could not be removed: ${removeError.message}`;
      }catch(removeError){message+=` Previous picture could not be removed: ${removeError.message}`}
    }
    photoMessage.textContent=message;
  }catch(error){
    let message=error.message;
    console.error('Profile photo upload failed:',error);
    if(uploadedPath){
      try{
        const {error:cleanupError}=await supabaseClient.storage.from('profile-photos').remove([uploadedPath]);
        if(cleanupError)message+=` Cleanup failed for profile-photos/${uploadedPath}: ${cleanupError.message}`;
      }catch(cleanupError){message+=` Cleanup failed for profile-photos/${uploadedPath}: ${cleanupError.message}`}
    }
    photoMessage.textContent=`Unable to upload profile picture: ${message}`;
  }finally{
    button.disabled=false;
    button.textContent='Upload picture';
  }
});

loadProfile().catch(error=>{profileLoadMessage.textContent=error.message});
window.addEventListener('beforeunload',()=>{if(previewUrl)URL.revokeObjectURL(previewUrl)});
